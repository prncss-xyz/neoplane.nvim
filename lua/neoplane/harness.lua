local M = {}

local artifact_cwd = require("neoplane.terms.artifacts.cwd")
local config = require("neoplane.config")
local paths = require("neoplane.terms.artifacts.paths")
local text_lock = require("neoplane.helpers.text_lock")
local last_created_artifact

local function sanitize_branch(summary)
	local branch = summary:lower():gsub("[^%w%s._-]", ""):gsub("%s+", "-")
	return branch:gsub("^-+", ""):gsub("-+$", "")
end

local function existing_branches(root, callback)
	vim.system({ "git", "branch", "-a" }, { cwd = root, text = true }, function(result)
		if result.code ~= 0 then
			callback({})
			return
		end

		local seen = {}
		for line in result.stdout:gmatch("[^\n]+") do
			local name = line:sub(3) -- strip leading 2-char marker ('* ', '  ')
			name = name:gsub("^remotes/[^/]+/", "") -- strip remotes/<remote>/
			if name ~= "" and not name:match(" -> ") then
				seen[name] = true
			end
		end
		callback(seen)
	end)
end

local function find_free_name(name, seen, directory)
	local function taken(name)
		return seen[name] or (directory and vim.uv.fs_stat(vim.fs.joinpath(directory, name)) ~= nil)
	end
	if not taken(name) then
		return name
	end
	for n = 0, 999 do
		local candidate = string.format("%s-%03d", name, n)
		if not taken(candidate) then
			return candidate
		end
	end
	error("No available task name for " .. name)
end

---Assert that the default agent has a one-shot command, its own or else `queries.default`, and return it.
---@return string
function M.assert_query_command()
	local agent = require("neoplane.agent_selection").default()
	local queries = config.queries or {}
	return assert(
		queries[agent] or queries.default,
		agent and "No query command for agent " .. agent or "No query command: no agent is configured"
	)
end

---`name` with its leading commit type replaced by `todo`, which is prepended when `name` starts with neither.
---@param name string Trimmed, non-empty task name.
---@return string todo
---@return string? replaced The commit type taken out of `name`.
local function todo_name(name)
	local word, rest = name:match("^(%S+)(.*)$")
	local lower = word:lower()
	if paths.is_commit_type(lower) then
		return "todo" .. rest, lower
	end
	if lower == "todo" then
		return "todo" .. rest
	end
	return "todo " .. name
end

local function task_name(input, callback, root, on_failure)
	root = root or vim.fs.root(0, ".git") or vim.uv.cwd()
	local command = vim.split(M.assert_query_command(), "%s+", { trimempty = true })
	vim.notify("Naming task...", vim.log.levels.INFO)
	local prompt = config.tasks.create_task_name:gsub("{input}", function()
		return input
	end)
	local stdin = prompt
	for index, argument in ipairs(command) do
		if argument:find("{prompt}", 1, true) then
			command[index] = argument:gsub("{prompt}", function()
				return prompt
			end)
			stdin = nil
		end
	end
	local function on_result(result)
		text_lock.schedule(function()
			local message = result.code ~= 0 and (result.stderr and result.stderr ~= "" and result.stderr or "Task naming query failed")
				or (vim.trim(result.stdout) == "" and "create-task-name returned an empty name")
			if message then
				if on_failure then
					vim.notify(message, vim.log.levels.ERROR)
					return on_failure(false)
				end
				error(message)
			end
			local name = vim.trim(result.stdout)
			callback(name, root)
		end)
	end
	local opts = { cwd = root, text = true, stdin = stdin }
	if not on_failure then
		return vim.system(command, opts, on_result)
	end
	local ok, result = pcall(vim.system, command, opts, on_result)
	if not ok then
		vim.notify(result, vim.log.levels.ERROR)
		on_failure(false)
	end
end

local function branch_name(input, callback, root)
	task_name(input, function(name, project_root)
		local branch = sanitize_branch(name)
		assert(branch ~= "", "create-branch-name returned an empty name")
		existing_branches(
			project_root,
			vim.schedule_wrap(function(seen)
				callback(find_free_name(branch, seen), project_root)
			end)
		)
	end, root)
end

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

function M.create_artifact(input, filename, root, directory, status, finish)
	local artifacts = config.dirs.artifacts

	local function create(target, project_root)
		vim.fn.mkdir(target, "p")
		task_name(input, function(name)
			if name == "." or name == ".." or name:find("/") then
				local message = "Task name must be a single directory name"
				if finish then
					vim.notify(message, vim.log.levels.ERROR)
					return finish(false)
				end
				error(message)
			end
			local commit_type
			if status == "todo" then
				name, commit_type = todo_name(name)
			end
			local directory = vim.fs.joinpath(target, find_free_name(name, {}, target))
			vim.fn.mkdir(directory, "p")
			local path = vim.fs.joinpath(directory, filename)
			assert(vim.fn.writefile(vim.split(input, "\n", { plain = true }), path) == 0, "Failed to write " .. path)
			if status then
				local yaml = require("neoplane.yaml")
				local frontmatter = yaml.read_file(path)
				frontmatter.status = status
				if commit_type then
					frontmatter.type = commit_type
				end
				yaml.write_file(path, frontmatter)
			end
			last_created_artifact = path
			vim.notify("Created " .. assert(vim.fs.relpath(artifacts, path)), vim.log.levels.INFO)
			if finish then finish(true) end
		end, project_root, finish)
	end

	local function create_in(selected)
		local project = paths.artifact_project(selected)
		local project_root = artifact_cwd.resolve(selected) or (project and paths.default_checkout(project)) or selected
		create(selected, project_root)
	end

	if directory then
		create_in(directory)
		return
	end

	M.select_artifact_directory(root, create_in)
end

function M.focus_last_created_artifact()
	if not last_created_artifact then
		vim.notify("No artifact has been created in this session", vim.log.levels.WARN)
		return
	end
	require("neoplane.helpers.file_windows").show(last_created_artifact)
end

function M.artifact_to_worktree(branch, opts)
	vim.notify("Creating worktree " .. branch .. "...", vim.log.levels.INFO)
	require("neoplane.git").create_worktree(branch, function(_, worktree_path)
		opts.cwd = worktree_path
		require("neoplane.terms").focus(opts)
	end)
end

function M.input_to_worktree(input, prompt, opts)
	branch_name(input, function(branch)
		opts.cmd = opts.cmd .. prompt
		M.artifact_to_worktree(branch, opts)
	end)
end

local function pi_prompt(command)
	return function(file, dir)
		return {
			key = "pi",
			cwd = dir,
			cmd = string.format("p /%s @%q", command, file),
		}
	end
end

local prompts = {
	plan = pi_prompt("implement"),
}

local function artifact_branch_task(path)
	if vim.fs.relpath(config.dirs.artifacts, vim.fs.abspath(path)) == nil then
		return nil
	end
	local identity = paths.source(path)
	local task = identity.source:match("^(.*)%.md$")
	if not prompts[task] then
		return nil
	end
	return identity, task
end

local function with_worktree(path)
	local identity, task = artifact_branch_task(path)
	if not identity then
		vim.notify("Artifact filename must identify a configured task", vim.log.levels.ERROR)
		return
	end
	local checkout = paths.checkout(identity.project, paths.branch(identity))
	local command = prompts[task](path, checkout)
	command.artifact_dir = identity.folder
	command.artifact_source = identity.file
	command.task_path = paths.task_file(identity)
	command.task_project = identity.project
	local terms = require("neoplane.terms")
	local placeholder = vim.tbl_extend("force", command, { name = command.key })
	placeholder.cwd = nil
	local forking = terms.fork(placeholder, vim.v.count > 0 and vim.v.count or nil)
	if not forking then
		return
	end
	local start_guard = require("neoplane.terms.start_guard")
	start_guard.wrap(forking, function()
		require("neoplane.git").ensure_worktree(
			checkout,
			start_guard.wrap(forking, function(ok)
				if not ok then
					return start_guard.fail(forking, "no worktree at " .. checkout)
				end
				forking.cwd = checkout
				paths.link(checkout, identity.folder, identity.file)
				terms.focus(command, forking)
			end)
		)
	end)()
end

function M.with_worktree()
	with_worktree(vim.api.nvim_buf_get_name(0))
end

-- TODO: bind
function M.pick_with_worktree(include_dirty)
	local dirs = config.dirs
	local files = vim.fs.find(function(name, path)
		if not name:match("%.md$") then
			return false
		end
		local relative = vim.fs.relpath(dirs.artifacts, vim.fs.joinpath(path, name))
		if relative == nil then
			return false
		end
		local identity = artifact_branch_task(vim.fs.joinpath(path, name))
		if identity == nil then
			return false
		end
		return not paths.is_direct_repo(identity.project)
			and (include_dirty or vim.fn.isdirectory(paths.checkout(identity.project, identity.branch)) == 0)
	end, { path = dirs.artifacts, type = "file", limit = math.huge })
	table.sort(files)

	vim.ui.select(files, {
		prompt = "Artifact Worktree",
		format_item = function(path)
			return assert(vim.fs.relpath(dirs.artifacts, path))
		end,
	}, function(path)
		if path then
			with_worktree(path)
		end
	end)
end

return M
