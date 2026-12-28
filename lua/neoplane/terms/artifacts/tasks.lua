local discovery = require("neoplane.helpers.discovery")
local M = {}

local root
local tasks = {}
local files = {}
local projects
local watchers = {}
local listeners = {}
local refresh_timer
local started = false
local generation = 0
local rebuilding = false
local rebuild_again = false
local refresh_callbacks = {}
local queued_refresh_callbacks = {}

local function stop_watchers()
	for _, watcher in ipairs(watchers) do
		watcher:stop()
		if not watcher:is_closing() then
			watcher:close()
		end
	end
	watchers = {}
end

local function frontmatter_text(text)
	return text:match("^%-%-%-%s*\n(.-)\n[%.-][%.-][%.-]%s*\n")
end

local function explicit_field(text, name)
	local frontmatter = frontmatter_text(text)
	if not frontmatter then
		return nil
	end
	local value = ("\n" .. frontmatter):match("\n" .. name .. ":[ \t]*([^\n#]+)")
	if not value then
		return nil
	end
	value = vim.trim(value)
	local quote = value:sub(1, 1)
	if (quote == '"' or quote == "'") and value:sub(-1) == quote then
		value = value:sub(2, -2)
	end
	return value
end

local function explicit_dependencies(text)
	local frontmatter = frontmatter_text(text)
	local result = {}
	if not frontmatter then
		return result
	end
	local value = frontmatter:match("\n?dependencies?:[ \t]*([^\n]*)")
	if not value then
		return result
	end
	local function add(item)
		item = vim.trim(item:gsub("%s+#.*$", ""))
		local quote = item:sub(1, 1)
		if (quote == '"' or quote == "'") and item:sub(-1) == quote then
			item = item:sub(2, -2)
		end
		if item ~= "" then
			table.insert(result, item)
		end
	end
	if value:match("^%s*%[") then
		for item in value:gmatch("[^%[%],]+") do
			add(item)
		end
	elseif vim.trim(value) ~= "" then
		add(value)
	else
		local tail = frontmatter:match("\n?dependencies?:[^\n]*\n(.*)") or ""
		for line in tail:gmatch("[^\n]+") do
			local item = line:match("^%s+%-%s+(.+)$") or line:match("^%-%s+(.+)$")
			if not item then
				break
			end
			add(item)
		end
	end
	return result
end

local function notify_listeners()
	for listener in pairs(listeners) do
		local ok, err = pcall(listener)
		if not ok then
			vim.notify("Task index listener failed: " .. tostring(err), vim.log.levels.ERROR)
		end
	end
end

local request_rebuild

local function watch(target, dir)
	local watcher = assert(vim.uv.new_fs_event())
	local ok = watcher:start(dir.path, { recursive = dir.recursive or false }, function(_, name)
		if refresh_timer and (not dir.file or not name or name == dir.file) then
			refresh_timer:stop()
			refresh_timer:start(100, 0, vim.schedule_wrap(request_rebuild))
		end
	end)
	if ok then
		table.insert(target, watcher)
	else
		watcher:close()
	end
end

local function relative_to(directory, path)
	return vim.fs.abspath(path:sub(1, 1) == "/" and path or vim.fs.joinpath(directory, path))
end

local function git_directory(path)
	local directory = vim.fs.joinpath(path, ".git")
	local stat = discovery.stat(directory)
	if not stat then
		return nil
	end
	if stat.type == "file" then
		local target = (discovery.read(directory) or ""):match("^gitdir: ([^\r\n]+)")
		if not target then
			return nil
		end
		directory = relative_to(path, target)
	end
	local common = (discovery.read(vim.fs.joinpath(directory, "commondir")) or ""):match("^[^\r\n]+")
	if common then
		directory = relative_to(directory, common)
	end
	return discovery.realpath(directory) or vim.fs.normalize(directory)
end

local function scan_projects(next_watchers)
	local branches = {}
	local checkouts = {}
	local config = require("neoplane.config")
	local project_root = config.dirs.projects
	if config.tasks.forked then
		assert(project_root, "Projects directory is not configured")
	end
	local function checkout(path, watch_git)
		if watch_git then
			watch(next_watchers, { path = path, file = ".git" })
		end
		local git_dir = git_directory(path)
		if git_dir then
			table.insert(checkouts, { path = path, git_dir = git_dir })
		end
	end
	if project_root then
		watch(next_watchers, { path = project_root })
		local handle = discovery.scandir(project_root)
		if handle then
			checkout(project_root)
			while true do
				local project, kind = vim.uv.fs_scandir_next(handle)
				if not project then
					break
				end
				if kind == "directory" then
					local directory = vim.fs.joinpath(project_root, project)
					watch(next_watchers, { path = directory })
					checkout(directory)
					branches[project] = {}
					for branch, branch_kind in discovery.dir(directory) do
						if branch_kind == "directory" then
							branches[project][branch] = true
							if branch ~= ".git" then
								checkout(vim.fs.joinpath(directory, branch), true)
							end
						end
					end
				end
			end
		end
	end
	table.sort(checkouts, function(left, right)
		return left.path < right.path
	end)
	return { branches = branches, checkouts = checkouts }
end

local function scan_task_context(next_watchers, candidates)
	local next_projects = scan_projects(next_watchers)
	local paths = require("neoplane.terms.artifacts.paths")
	local forked = {}
	for _, candidate in ipairs(candidates) do
		local branches = next_projects.branches[candidate.project]
		if branches then
			local branch = paths.source(candidate.path).branch
			forked[candidate] = not paths.is_default(branch) and branches[branch] == true
		end
	end
	local dependency_root = vim.fs.abspath(root)
	while not discovery.stat(vim.fs.joinpath(dependency_root, ".git")) do
		local parent = vim.fs.dirname(dependency_root)
		if not parent or parent == dependency_root then
			dependency_root = root
			break
		end
		dependency_root = parent
	end
	return { projects = next_projects, forked = forked, dependency_root = dependency_root }
end

local function finish_rebuild(id, next_watchers, next_files, candidates, context)
	local next_tasks = {}
	local pending = #candidates
	local function complete()
		pending = pending - 1
		if pending > 0 or id ~= generation then
			return
		end
		local flat_parts = {}
		local directory_parts = {}
		for _, task in ipairs(next_tasks) do
			local key = table.concat(task.parts, "/")
			if task.flat then
				flat_parts[key] = true
			else
				directory_parts[key] = true
			end
		end
		for _, task in ipairs(next_tasks) do
			local key = table.concat(task.parts, "/")
			if flat_parts[key] and directory_parts[key] then
				task.logical_status = "ERROR:DUPLICATE"
			end
		end
		local by_path = {}
		for _, task in ipairs(next_tasks) do
			by_path[vim.fs.normalize(task.path)] = task
		end
		local function resolve(task, name)
			local path
			if name:match("^%./") and not vim.tbl_contains(vim.split(name, "/", { plain = true }), "..") then
				path = vim.fs.joinpath(task.cwd, name)
			elseif name:match("^~/") then
				path = vim.fs.joinpath(vim.uv.os_homedir(), name:sub(3))
			elseif name:match("^/") then
				path = name
			elseif not name:match("^%.") then
				path = vim.fs.joinpath(context.dependency_root, name)
			end
			local dependency = path and by_path[vim.fs.normalize(path)]
			return dependency and { dependency } or {}
		end
		for _, task in ipairs(next_tasks) do
			for _, name in ipairs(task.dependencies) do
				for _, dependency in ipairs(resolve(task, name)) do
					table.insert(dependency.dependents, table.concat(task.parts, "/"))
				end
			end
		end
		local config = require("neoplane.config").tasks
		local blocking = config.blocking
		local order = require("neoplane.terms.artifacts.statuses").order()
		local visited, stack, positions = {}, {}, {}
		local function visit(task)
			if positions[task] then
				for index = positions[task], #stack do
					stack[index].logical_status = "ERROR:CIRCULAR DEPENENCIES"
				end
				return
			end
			if visited[task] then
				return
			end
			positions[task] = #stack + 1
			table.insert(stack, task)
			local dependencies = {}
			for _, name in ipairs(task.dependencies) do
				for _, dependency in ipairs(resolve(task, name)) do
					visit(dependency)
					table.insert(dependencies, dependency)
				end
			end
			local indirect_error = false
			for _, dependency in ipairs(dependencies) do
				local dependency_status = dependency.logical_status
				if vim.startswith(dependency_status, "ERROR:") then
					indirect_error = true
				elseif blocking and not vim.tbl_contains(blocking.unblock, dependency_status) then
					task.dependency_blocked = true
				end
			end
			if not vim.startswith(task.logical_status, "ERROR:") then
				local status = task.status or config.default_status
				local blocked = task.blocked or task.dependency_blocked
				if indirect_error then
					task.logical_status = "ERROR:INDIRECT"
				elseif blocked and blocking and order[status] and order[status] < order[blocking.status] then
					task.logical_status = blocking.status
				else
					task.logical_status = status
				end
			end
			table.remove(stack)
			positions[task] = nil
			visited[task] = true
		end
		for _, task in ipairs(next_tasks) do
			visit(task)
		end
		tasks = next_tasks
		files = next_files
		projects = context.projects
		stop_watchers()
		watchers = next_watchers
		rebuilding = false
		local callbacks = refresh_callbacks
		refresh_callbacks, queued_refresh_callbacks = queued_refresh_callbacks, {}
		notify_listeners()
		for _, callback in ipairs(callbacks) do
			callback()
		end
		if rebuild_again then
			rebuild_again = false
			request_rebuild()
		end
	end
	if pending == 0 then
		pending = 1
		complete()
		return
	end

	for _, candidate in ipairs(candidates) do
		discovery.read_file(candidate.path, function(data)
			local text = data or ""
			if id ~= generation then
				return
			end
			candidate.status = require("neoplane.terms.artifacts.statuses").resolve(
				explicit_field(text, "status") or require("neoplane.config").tasks.default_status,
				candidate.present,
				context.forked[candidate] == true
			)
			candidate.block_reasons =
				require("neoplane.terms.artifacts.blocks").reasons(candidate.block_present or candidate.present)
			candidate.blocked = #candidate.block_reasons > 0
			candidate.dependency_blocked = false
			candidate.logical_status = candidate.status
			candidate.dependencies = explicit_dependencies(text)
			candidate.dependents = {}
			table.insert(next_tasks, candidate)
			complete()
		end)
	end
end

local function rebuild()
	rebuilding = true
	generation = generation + 1
	local id = generation
	local next_watchers = {}
	local recursive = vim.fn.has("macunix") == 1 or vim.fn.has("win32") == 1
	if recursive then
		watch(next_watchers, { path = root, recursive = true })
	end
	local next_files = {}
	local candidates = {}
	local pending = 1

	local function done()
		pending = pending - 1
		if pending == 0 then
			discovery.run(function()
				return scan_task_context(next_watchers, candidates)
			end, function()
				return id == generation
			end, function(ok, result)
				if id ~= generation then
					return
				end
				if not ok then
					error(result, 0)
				end
				finish_rebuild(id, next_watchers, next_files, candidates, result)
			end)
		end
	end

	local function visit(dir, parts)
		if not recursive then
			watch(next_watchers, { path = dir })
		end
		pending = pending + 1
		vim.uv.fs_scandir(
			dir,
			vim.schedule_wrap(function(err, handle)
				if id ~= generation then
					return
				end
				if err or not handle then
					done()
					return
				end
				local directory_files = {}
				local child_dirs = {}
				while true do
					local name, kind = vim.uv.fs_scandir_next(handle)
					if not name then
						break
					end
					if not vim.startswith(name, ".") then
						local path = vim.fs.joinpath(dir, name)
						if kind == "file" then
							directory_files[path] = true
							next_files[path] = { executable = false }
							local file_path = path
							pending = pending + 1
							vim.uv.fs_stat(
								file_path,
								vim.schedule_wrap(function(stat_error, stat)
									if id == generation and not stat_error and stat then
										next_files[file_path].executable = bit.band(stat.mode, 73) ~= 0
									end
									done()
								end)
							)
						elseif kind == "directory" then
							table.insert(child_dirs, name)
						end
					end
				end

				local in_project = #parts > 0
				local task_file = vim.fs.joinpath(dir, "task.md")
				local present = {}
				for path in pairs(directory_files) do
					present[vim.fs.basename(path)] = true
				end
				local block_files = { [""] = {} }
				for name in pairs(present) do
					local branch = name:match("^(.*)%.task%.md$")
					if branch then
						block_files[branch] = {}
					end
				end
				for name in pairs(present) do
					local stem = name:match("^(.+)%.blocked%.md$") or name:match("^(.+)%.unblocked%.md$")
					if stem then
						local owner = ""
						for branch in pairs(block_files) do
							if branch ~= "" and #branch > #owner and vim.startswith(stem, branch .. ".") then
								owner = branch
							end
						end
						block_files[owner][name:sub(#owner + (owner == "" and 1 or 2))] = true
					end
				end
				if in_project and directory_files[task_file] then
					table.insert(candidates, {
						project = parts[1],
						branch = parts[#parts],
						parts = vim.deepcopy(parts),
						cwd = dir,
						path = task_file,
						files = directory_files,
						present = present,
						block_present = block_files[""],
						flat = false,
					})
				end
				for path in pairs(directory_files) do
					local branch = vim.fs.basename(path):match("^(.*)%.task%.md$")
					if in_project and branch then
						local task_parts = vim.deepcopy(parts)
						table.insert(task_parts, branch)
						local flat_present = {}
						for name in pairs(present) do
							if vim.startswith(name, branch .. ".") then
								flat_present[name:sub(#branch + 2)] = true
							end
						end
						table.insert(candidates, {
							project = task_parts[1],
							branch = task_parts[#task_parts],
							parts = task_parts,
							cwd = dir,
							path = path,
							files = { [path] = true },
							present = flat_present,
							block_present = block_files[branch],
							flat = true,
						})
					end
				end
				for _, name in ipairs(child_dirs) do
					local child_parts = vim.deepcopy(parts)
					table.insert(child_parts, name)
					visit(vim.fs.joinpath(dir, name), child_parts)
				end
				done()
			end)
		)
	end

	visit(root, {})
	done()
end

request_rebuild = function()
	if rebuilding then
		rebuild_again = true
		return
	end
	rebuild()
end

function M.start()
	if started then
		return
	end
	started = true
	root = assert(require("neoplane.config").dirs.artifacts, "Artifact directory is not configured")
	refresh_timer = assert(vim.uv.new_timer())
	request_rebuild()
end

---Rebuild the index, then call `callback` once it reflects every artifact written before this call.
---@param callback fun()
function M.refresh(callback)
	M.start()
	table.insert(rebuilding and queued_refresh_callbacks or refresh_callbacks, callback)
	request_rebuild()
end

function M.get()
	M.start()
	return tasks
end

function M.projects()
	M.start()
	return projects
end

function M.files(dir)
	M.start()
	local result = {}
	dir = vim.fs.normalize(dir)
	local prefix = dir .. "/"
	for path in pairs(files) do
		if path == dir or vim.startswith(path, prefix) then
			table.insert(result, path)
		end
	end
	table.sort(result)
	return result
end

function M.executables(dir)
	M.start()
	local result = {}
	dir = vim.fs.normalize(dir)
	local prefix = dir .. "/"
	for path, metadata in pairs(files) do
		if metadata.executable and (path == dir or vim.startswith(path, prefix)) then
			table.insert(result, path)
		end
	end
	table.sort(result)
	return result
end

---Logical status of the indexed task at `path`, or nil when it is not indexed.
---@param path string
---@return string|nil
function M.status(path)
	path = vim.fs.normalize(vim.fs.abspath(path))
	for _, task in ipairs(M.get()) do
		if task.path == path then
			return task.logical_status
		end
	end
end

local function part_precedes(left, right)
	local left_number = tonumber(left:match("^%d+"))
	local right_number = tonumber(right:match("^%d+"))
	if left_number and right_number and left_number ~= right_number then
		return left_number < right_number
	end
	if (left_number == nil) ~= (right_number == nil) then
		return left_number == nil
	end
	return left < right
end

function M.precedes(left, right)
	for index = 1, math.min(#left, #right) do
		if left[index] ~= right[index] then
			return part_precedes(left[index], right[index])
		end
	end
	return #left > #right
end

---Tasks with an `auto` field accepted by `predicate`, preferring the alphabetically first
---directory at every level, then the most deeply nested task. Parts without a leading ordering
---number come before numbered ones; numbered parts sort by number.
---@param predicate? fun(task: table): boolean
---@return table[]
function M.auto_tasks(predicate)
	local result = vim.tbl_filter(function(task)
		return predicate == nil or predicate(task)
	end, M.get())
	table.sort(result, function(left, right)
		return M.precedes(left.parts, right.parts)
	end)
	return result
end

---The `name` frontmatter field of the task file `task`, read line by line so that malformed YAML elsewhere in the
---block does not hide it. Nil without such a file, a terminated block or the field.
---@param task string
---@param name string
---@return string?
function M.field(task, name)
	if discovery.is_async() then
		local text = discovery.read(task)
		return text and explicit_field(text .. "\n", name) or nil
	end
	if vim.fn.filereadable(task) == 0 then
		return nil
	end
	return explicit_field(table.concat(vim.fn.readfile(task), "\n") .. "\n", name)
end

--- Whether the task owning an artifact source runs its steps in a forked checkout.
--- Reads the `fork` frontmatter field of the owner task.md; defaults to true.
function M.fork(path)
	local task = require("neoplane.terms.artifacts.paths").source(path).task
	if not task then
		return true
	end
	local value = M.field(task, "fork")
	if value == nil then
		return true
	end
	assert(value == "true" or value == "false", "Task fork must be true or false: " .. task)
	return value == "true"
end

function M.subscribe(listener)
	listeners[listener] = true
	return function()
		listeners[listener] = nil
	end
end

function M.latest(candidates, predicate)
	local paths = {}
	for _, task in ipairs(candidates) do
		if predicate(task) then
			for path in pairs(task.files) do
				paths[path] = true
			end
		end
	end
	local latest = require("neoplane.terms.artifacts.cwd").latest_file(paths)
	if latest then
		return latest
	end
	for path in pairs(paths) do
		local stat = assert(vim.uv.fs_stat(path), "Artifact file not found: " .. path)
		local modified = stat.mtime.sec * 1000000000 + stat.mtime.nsec
		if latest == nil or modified > latest.modified or (modified == latest.modified and path < latest.path) then
			latest = { path = path, modified = modified }
		end
	end
	return latest
end

return M
