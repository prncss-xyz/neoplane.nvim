local M = {}

local artifact_cwd = require("neoplane.terms.artifacts.cwd")
local config = require("neoplane.config")
local paths = require("neoplane.terms.artifacts.paths")
local last_created_artifact
local pending_scopes = {}

---Pick the scope a new task goes in, offering those of `root`'s checkout first; deeper folders are offered as their
---scope.
---@param root string Checkout under the projects directory.
---@param callback fun(directory: string)
function M.select_artifact_directory(root, callback)
	local artifacts = config.dirs.artifacts
	local directories = {}
	local seen = {}
	local function add_directory(path)
		local relative = assert(vim.fs.relpath(artifacts, path), "Task directory must be inside artifacts directory")
		if relative == "." then
			return
		end
		local scope_parts = vim.list_slice(vim.split(relative, "/", { plain = true }), 1, 2)
		path = paths.task_directory(vim.fs.joinpath(artifacts, unpack(scope_parts)))
		if not seen[path] then
			seen[path] = true
			table.insert(directories, path)
		end
	end

	local project_directory = artifact_cwd.for_project(root)
	for _, branch_directory in ipairs(artifact_cwd.artifact_folders(root)) do
		if branch_directory ~= project_directory then
			add_directory(branch_directory)
		end
	end
	if project_directory then
		add_directory(project_directory)
	end

	local existing_directories = {}
	local function is_visible(name)
		return not vim.startswith(vim.fs.basename(name), ".")
	end
	for name, kind in vim.fs.dir(artifacts, { depth = 2, skip = is_visible }) do
		local path = vim.fs.joinpath(artifacts, name)
		if kind == "directory" and is_visible(name) then
			table.insert(existing_directories, path)
		end
	end
	table.sort(existing_directories)
	for _, path in ipairs(existing_directories) do
		add_directory(path)
	end
	vim.ui.select(directories, {
		prompt = "Select artifact directory",
		format_item = function(path)
			return assert(vim.fs.relpath(artifacts, path))
		end,
	}, function(selected)
		if selected then
			callback(selected)
		end
	end)
end

local function task_directory_exists(artifacts, directory)
	local path = artifacts
	for part in directory:sub(#artifacts + 1):gmatch("[^/]+") do
		path = vim.fs.joinpath(path, part)
		local stat, err, code = vim.uv.fs_lstat(path)
		if not stat then
			assert(code == "ENOENT", err)
			return false
		end
		assert(
			stat.type == "directory",
			"Task destination component is not a directory visible in the task panel: " .. path
		)
	end
	return true
end

local function task_files(artifacts, directory)
	local files = {}
	if not task_directory_exists(artifacts, directory) then
		return files
	end
	local scan, err, code = vim.uv.fs_scandir(directory)
	if not scan then
		assert(code == "ENOENT", err)
		return files
	end
	for name, kind in vim.uv.fs_scandir_next, scan do
		if not vim.startswith(name, ".") then
			local path = vim.fs.joinpath(directory, name)
			if kind == "directory" then
				local task = vim.fs.joinpath(path, "task.md")
				local stat, stat_error, stat_code = vim.uv.fs_lstat(task)
				assert(stat or stat_code == "ENOENT", stat_error)
				if stat and stat.type == "file" then
					files[task] = true
				end
			end
		end
	end
	return files
end

local function task_request(draft, directory, status)
	assert(not directory:find("[\r\n]"), "Task destination cannot contain line breaks")
	assert(type(status) == "string" and status ~= "", "A task status is required")
	assert(not status:find("[\r\n]"), "Task status cannot contain line breaks")
	local skill = config.tasks.create_task_skill
	assert(type(skill) == "string" and skill ~= "", "Invalid tasks.create_task_skill")
	local artifacts = vim.fs.normalize(vim.fs.abspath(config.dirs.artifacts), { plain = true })
	directory = vim.fs.normalize(vim.fs.abspath(directory), { plain = true })
	local prefix = artifacts:gsub("/+$", "") .. "/"
	assert(vim.startswith(directory, prefix) and directory ~= artifacts, "Task destination must be inside a project")
	local relative = directory:sub(#prefix + 1)
	assert(not relative:find("^%.") and not relative:find("/%."), "Task destination must be visible in the task panel")
	local parts = vim.split(relative, "/", { plain = true })
	local project, scope = parts[1], parts[2] or "misc"
	local target = parts[2] and directory or vim.fs.joinpath(directory, scope)
	local name = require("neoplane.agent_selection").default()
	assert(name, "No default agent is configured to create tasks")
	local agent = vim.iter(config.agents):find(function(candidate)
		return candidate.name == name
	end)
	local adapter = require("neoplane.agents." .. name)
	local command = agent.command or {}
	if not adapter.headless or not adapter.skill or command.cmd then
		error("The default agent " .. name .. " does not support headless task creation", 0)
	end
	local cwd = artifact_cwd.resolve(target) or paths.default_checkout(project)
	if not cwd then
		local project_dir = vim.fs.joinpath(artifacts, project)
		cwd = target
		while not paths.is_directory(cwd) do
			assert(cwd ~= project_dir, "No checkout or artifact directory for " .. project)
			cwd = vim.fs.dirname(cwd)
		end
	end
	local item = vim.tbl_extend("force", { writable_dirs = adapter.writable_dirs }, command, {
		tag = "agent",
		agent = name,
		cwd = cwd,
		artifact_dir = target,
		artifacts_dir = artifacts,
		skip_git_repo_check = true,
		prompt = string.format(adapter.skill, skill) .. " " .. table.concat({ relative, status, draft }, "\n"),
	})
	item.cmd = adapter.headless(item)
	return project .. "/" .. scope, item
end

local function run_task_skill(item)
	local cwd, target, artifacts = item.cwd, item.artifact_dir, item.artifacts_dir
	for _, middleware in ipairs(config.middlewares or {}) do
		if middleware ~= "agents" then
			local result, err = vim.async.await(function(done)
				local next_item = require("neoplane.middlewares." .. middleware)(item, done)
				if next_item then
					done(next_item)
				end
			end)
			assert(result, err)
			item = result
		end
	end
	assert(vim.islist(item.cmd) and #item.cmd > 0, "Headless task creation requires a command argument list")
	local ctx = { cwd = cwd, path = cwd, artifact_dir = target }
	local env = require("neoplane.put.init").expand_values(item.env, ctx)
	local system = require("neoplane.helpers.system")
	task_directory_exists(artifacts, target)
	return vim.async.await(3, system, item.cmd, { cwd = cwd, env = env, text = true })
end

local function diagnostic(message, output)
	output = vim.trim(output or "")
	return output == "" and message or message .. "\n\n" .. output
end

function M.create_task(draft, directory, status, finish)
	local function complete(message, success)
		vim.notify(message, success and vim.log.levels.INFO or vim.log.levels.ERROR)
		if finish then
			finish(success)
		end
	end
	local prepared, scope, item = pcall(task_request, draft, directory, status)
	if not prepared then
		return complete(tostring(scope), false)
	end
	if pending_scopes[scope] then
		return complete("Task creation is already in progress for " .. scope, false)
	end
	local artifacts, target = item.artifacts_dir, item.artifact_dir
	local scanned, before = pcall(task_files, artifacts, target)
	if not scanned then
		return complete("Cannot check the task destination: " .. tostring(before), false)
	end
	local name = item.agent
	local prefix = artifacts:gsub("/+$", "") .. "/"
	pending_scopes[scope] = true
	vim.notify("Creating task with " .. name .. "…", vim.log.levels.INFO)
	vim.async
		.run(function()
			local ok, result, err = pcall(run_task_skill, item)
			pending_scopes[scope] = nil
			if not ok or not result then
				local reason = tostring(ok and err or result):gsub("\nstack traceback:.*", "")
				return complete("Cannot launch " .. name .. " for task creation: " .. reason, false)
			end
			local output = vim.trim((result.stdout or "") .. "\n" .. (result.stderr or ""))
			if result.code ~= 0 or (result.signal or 0) ~= 0 then
				local cause = (result.signal or 0) ~= 0 and "signal " .. result.signal or "exit " .. result.code
				local message = name
					.. " failed ("
					.. cause
					.. "). Inspect "
					.. target
					.. " for partial results before retrying."
				return complete(diagnostic(message, output), false)
			end
			local checked, after = pcall(task_files, artifacts, target)
			if not checked then
				local message = "Cannot confirm task creation; inspect "
					.. target
					.. " before retrying: "
					.. tostring(after)
				return complete(diagnostic(message, output), false)
			end
			local created = {}
			for path in pairs(after) do
				if not before[path] then
					table.insert(created, path:sub(#prefix + 1))
				end
			end
			if #created == 0 then
				return complete(
					diagnostic("No new task in " .. target .. ". Inspect the destination before retrying.", output),
					false
				)
			end
			if #created > 1 then
				table.sort(created)
				local message = "More than one new task found; inspect before retrying:\n"
					.. table.concat(created, "\n")
				return complete(diagnostic(message, output), false)
			end
			last_created_artifact = prefix .. created[1]
			local report = vim.trim(result.stdout or "")
			complete(diagnostic("Created " .. created[1], report ~= "" and report or result.stderr), true)
		end)
		:raise_on_error()
end

function M.focus_last_created_artifact()
	if not last_created_artifact then
		vim.notify("No artifact has been created in this session", vim.log.levels.WARN)
		return
	end
	if not paths.task_exists(last_created_artifact) then
		return vim.notify("Task no longer exists: " .. last_created_artifact, vim.log.levels.WARN)
	end
	require("neoplane.helpers.file_windows").show(last_created_artifact)
end

return M
