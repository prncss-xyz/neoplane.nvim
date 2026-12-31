local discovery = require("neoplane.helpers.discovery")
local config = require("neoplane.config")
local dirs = config.dirs
local M = {}

local function parts_under(root, path)
	local relative = vim.fs.relpath(root, vim.fs.abspath(path))
	if relative == "." then
		return {}
	end
	return relative and vim.split(relative, "/", { plain = true, trimempty = true }) or nil
end

local function unique(paths)
	local seen, result = {}, {}
	for _, path in ipairs(paths) do
		if not seen[path] then
			seen[path] = true
			table.insert(result, path)
		end
	end
	table.sort(result)
	return result
end

local function location_key(path)
	path = vim.fs.normalize(vim.fs.abspath(path))
	return discovery.realpath(path) or path
end

local function unique_locations(paths)
	local seen, result = {}, {}
	for _, path in ipairs(paths) do
		path = vim.fs.normalize(vim.fs.abspath(path))
		local key = location_key(path)
		if not seen[key] then
			seen[key] = true
			table.insert(result, path)
		end
	end
	table.sort(result)
	return result
end

function M.is_directory(path)
	local stat = discovery.stat(path)
	return stat ~= nil and stat.type == "directory"
end

---Project of `checkout`, a path under the projects directory; nil for the projects directory itself.
---@param checkout string
---@return string?
function M.project(checkout)
	local parts = assert(parts_under(dirs.projects, checkout), "Checkout is outside projects directory")
	return parts[1]
end

function M.project_artifacts(project)
	return vim.fs.joinpath(dirs.artifacts, project)
end

---Directory a new task goes in: a project root maps to its `misc` scope, any other directory is kept.
function M.task_directory(path)
	local parts = assert(parts_under(dirs.artifacts, path), "Task directory must be inside artifacts directory")
	assert(#parts >= 1, "Task directory must be inside a project")
	return #parts == 1 and vim.fs.joinpath(path, "misc") or path
end

---Scope of the task file `path`, qualified by its project: the first directory below the project, or `misc` when the
---task is stored without one.
---@param path string
---@param project string
---@return string
function M.scope(path, project)
	local directory = M.task_directory(vim.fs.dirname(path))
	local parts = assert(parts_under(M.project_artifacts(project), directory), "Task outside its project: " .. path)
	return project .. "\0" .. parts[1]
end

function M.select_scope(project, callback)
	local root = M.project_artifacts(project)
	local scopes = {}
	if M.is_directory(root) then
		for name, kind in vim.fs.dir(root) do
			if kind == "directory" and not vim.startswith(name, ".") then
				table.insert(scopes, name)
			end
		end
	end
	table.sort(scopes)
	table.insert(scopes, "New scope…")
	vim.ui.select(scopes, { prompt = "Select scope" }, function(scope, index)
		if index == #scopes then
			vim.ui.input({ prompt = "New scope: " }, function(name)
				if name and name ~= "" then
					assert(name ~= "." and name ~= ".." and not name:find("/"), "Scope must be a directory name")
					callback(name)
				end
			end)
		elseif scope then
			callback(scope)
		end
	end)
end

--- GitHub repo of a project: the `remote` frontmatter field of its artifact index.md, else the project name.
function M.github_repo(project)
	local index = vim.fs.joinpath(M.project_artifacts(project), "index.md")
	local remote = vim.fn.filereadable(index) == 1 and require("neoplane.yaml").read_file(index).remote or nil
	assert(remote == nil or (type(remote) == "string" and remote ~= ""), "index.md remote must be a nonempty string")
	return remote or project
end

function M.artifact_project(path)
	local parts = parts_under(dirs.artifacts, path)
	return parts and parts[1] or nil
end

function M.checkout(project, branch)
	return vim.fs.joinpath(dirs.projects, project, branch)
end

---What the rebase in progress in `checkout` started from: `refs/heads/<branch>`, or `detached HEAD`. Nil when no
---rebase is in progress, including outside a repository, and while a running apply-backend rebase has yet to record it.
---@param checkout string
---@return string?
function M.rebase_head(checkout)
	local head_names, code = discovery.systemlist({
		"git",
		"-C",
		checkout,
		"rev-parse",
		"--path-format=absolute",
		"--git-path",
		"rebase-merge/head-name",
		"--git-path",
		"rebase-apply/head-name",
	})
	if code ~= 0 then
		return nil
	end
	for _, head_name in ipairs(head_names) do
		if discovery.is_async() then
			local head = discovery.read(head_name)
			if head then
				return head:match("^[^\r\n]+")
			end
		elseif vim.fn.filereadable(head_name) == 1 then
			return vim.fn.readfile(head_name)[1]
		end
	end
end

---Whether `checkout` has an apply-backend rebase in progress, which Git records no `head-name` for until it stops.
---@param checkout string
---@return boolean
function M.in_apply_rebase(checkout)
	local marker, code = discovery.system({
		"git",
		"-C",
		checkout,
		"rev-parse",
		"--path-format=absolute",
		"--git-path",
		"rebase-apply/rebasing",
	})
	return code == 0 and discovery.readable(vim.trim(marker))
end

---Whether `checkout` has a rebase of either backend in progress.
---@param checkout string
---@return boolean
function M.in_rebase(checkout)
	return M.rebase_head(checkout) ~= nil or M.in_apply_rebase(checkout)
end

---Working tree holding the directory `dir`, as Git resolves it, and the path of `dir` below it, which is empty or ends
---with `/`. Nil outside a working tree, as in a bare repository.
---@param dir string
---@return string? root
---@return string? prefix
function M.checkout_root(dir)
	local output = vim.fn.system({ "git", "-C", dir, "rev-parse", "--show-toplevel", "--show-prefix" })
	if vim.v.shell_error == 0 then
		return output:match("^([^\n]*)\n([^\n]*)")
	end
end

---Whether `dir` is itself the root of a working tree.
---@param dir string
---@return boolean
function M.is_checkout(dir)
	local root = M.checkout_root(dir)
	return root ~= nil and root == vim.uv.fs_realpath(dir)
end

---Branch checked out in `checkout`, or the one being rebased while a rebase has HEAD detached. Nil for any other
---detached HEAD, including while `rebase_head` has yet to name the branch, and outside a repository.
---@param checkout string
---@return string?
function M.current_branch(checkout)
	local output, code = discovery.system({ "git", "-C", checkout, "branch", "--show-current" })
	if code ~= 0 then
		return nil
	end
	local branch = vim.trim(output)
	if branch ~= "" then
		return branch
	end
	local head = M.rebase_head(checkout)
	return head and head:match("^refs/heads/(.+)$")
end

function M.is_default(branch)
	return branch == nil or vim.tbl_contains(config.default_branches, branch)
end

local function source_name(path)
	local filename = vim.fs.basename(path)
	local names = { "task.md", "plan.md", "design.md", "index.md" }
	for _, step in ipairs(require("neoplane.terms.artifacts.steps").all()) do
		vim.list_extend(names, type(step.source) == "table" and step.source or { step.source })
		if step.target then
			vim.list_extend(names, type(step.target) == "table" and step.target or { step.target })
		end
	end
	table.sort(names, function(a, b)
		return #a > #b
	end)
	for _, name in ipairs(names) do
		if filename == name or vim.endswith(filename, "." .. name) then
			return name
		end
	end
	return filename
end

function M.default_branch(project)
	for _, branch in ipairs(config.default_branches) do
		if M.is_directory(M.checkout(project, branch)) then
			return branch
		end
	end
	return config.default_branches[1]
end

local function task_branch(steps)
	if #steps < 2 then
		return nil
	end
	local last = steps[#steps]:gsub("^[%d ]*%d+ ", "")
	return require("neoplane.helpers.hash")(table.concat(steps, "/", 1, #steps - 1))
		.. "-"
		.. require("neoplane.helpers.slug")(last)
end

local function owner_steps(project, steps, prefixed)
	if not prefixed then
		return steps
	end
	local root = M.project_artifacts(project)
	for count = #steps, 0, -1 do
		local folder = vim.fs.joinpath(root, unpack(steps, 1, count))
		if discovery.readable(vim.fs.joinpath(folder, "task.md")) then
			return vim.list_slice(steps, 1, count)
		end
	end
end

--- Describe an artifact source and the branch of the task that owns it.
--- `steps` are the owner task's directories below the project, `task` its task.md (nil when there is none).
function M.source(path, name)
	path = vim.fs.abspath(path)
	local parts = assert(parts_under(dirs.artifacts, path), "Source is outside artifacts directory")
	assert(#parts >= 2, "Artifact source must be inside a project")
	name = name or source_name(path)
	local filename = table.remove(parts)
	local project = table.remove(parts, 1)
	local prefix = filename ~= name
			and assert(filename:match("^(.*)%." .. vim.pesc(name) .. "$"), "Source name does not match artifact")
		or nil
	local steps = owner_steps(project, parts, prefix ~= nil)
	local branch = steps and task_branch(steps)
	return {
		project = project,
		branch = branch or M.default_branch(project),
		default = branch == nil,
		steps = steps or {},
		task = steps and vim.fs.joinpath(
			M.project_artifacts(project),
			unpack(vim.list_extend(vim.list_slice(steps), { "task.md" }))
		) or nil,
		folder = vim.fs.dirname(path),
		file = path,
		source = name,
		identifier = prefix or vim.fs.basename(vim.fs.dirname(path)),
	}
end

---Task file that the artifact described by `identity` (see `source`) belongs to, whether or not it exists: the
---`task.md` beside it, or `<name>.task.md` for a `<name>.<source>` artifact.
function M.task_file(identity)
	if vim.fs.basename(identity.file) == identity.source then
		return vim.fs.joinpath(identity.folder, "task.md")
	end
	return vim.fs.joinpath(identity.folder, identity.identifier .. ".task.md")
end

local commit_types = { "feat", "fix", "build", "chore", "ci", "docs", "style", "refactor", "perf", "test", "revert" }

---@param word string?
---@return boolean
function M.is_commit_type(word)
	return vim.tbl_contains(commit_types, word)
end

---Commit subject of the task owning `path`, followed by its `implementation.md` when there is one. A `todo` task takes
---its type from its task file; a task without a commit type is a `feat`.
---@param path string
---@return string
function M.commit_message(path)
	local identity = M.source(path)
	assert(not identity.default, "Commit messages require a task on a non-default branch")
	local steps = identity.steps
	local name = steps[#steps]:gsub("^[%d ]*%d+ ", "")
	local prefix, change = name:match("^(%a+) (.+)$")
	if prefix == "todo" or name == "todo" or name:match("^todo%-%d%d%d$") then
		prefix, change = require("neoplane.terms.artifacts.tasks").field(identity.task, "type"), change or name
	elseif not M.is_commit_type(prefix) then
		change = name
	end
	if not M.is_commit_type(prefix) then
		prefix = "feat"
	end
	local scope = steps[1] ~= "misc" and "(" .. steps[1] .. ")" or ""
	local subject = prefix .. scope .. ": " .. change
	local body = vim.fs.joinpath(vim.fs.dirname(identity.task), "implementation.md")
	local text
	if discovery.is_async() then
		text = discovery.read(body)
	elseif vim.fn.filereadable(body) == 1 then
		text = table.concat(vim.fn.readfile(body), "\n")
	end
	if text then
		return subject .. "\n\n" .. vim.trim(text)
	end
	return subject
end

function M.branch(source)
	return source.branch
end

function M.step_name(source, step, variant)
	local parts = { step.name }
	if variant then
		table.insert(parts, variant)
	end
	table.insert(parts, source.branch)
	local sources = type(step.source) == "table" and step.source or { step.source }
	if vim.tbl_contains(sources, vim.fs.basename(source.file)) or source.identifier ~= source.branch then
		table.insert(parts, source.identifier)
	end
	return table.concat(parts, ":")
end

function M.branches(source)
	return require("neoplane.terms.artifacts.tasks").fork(source.file) and { source.branch } or {}
end

function M.folder_branches(folder)
	local branches = { M.source(vim.fs.joinpath(folder, "task.md")).branch }
	if M.is_directory(folder) then
		for name, kind in discovery.dir(folder) do
			if kind == "file" then
				vim.list_extend(branches, M.branches(M.source(vim.fs.joinpath(folder, name))))
			end
		end
	end
	return unique(branches)
end

---Project of `checkout`: the one it is lexically in, or else the one its real path is in below the real projects
---directory, or else the first project directory whose real path contains it, as for a project directory symlinked
---outside the projects directory. A sibling symlink thus never wins over a project inside the projects directory.
---@param checkout string
---@return string?
local function linking_project(checkout)
	local parts = parts_under(dirs.projects, checkout)
		or parts_under(location_key(dirs.projects), location_key(checkout))
	if parts then
		return parts[1]
	end
	if not M.is_directory(dirs.projects) then
		return nil
	end
	local real = location_key(checkout)
	for name in discovery.dir(dirs.projects) do
		if vim.fs.relpath(location_key(vim.fs.joinpath(dirs.projects, name)), real) then
			return name
		end
	end
end

---`folder` when it is inside `root` as written, its spelling under `root` when it is inside only after resolving
---symlinks, nil otherwise.
---@param root string
---@param folder string
---@return string?
local function inside(root, folder)
	if vim.fs.relpath(root, folder) then
		return folder
	end
	local relative = vim.fs.relpath(location_key(root), location_key(folder))
	return relative and vim.fs.normalize(vim.fs.joinpath(root, relative))
end

---Artifact sources and folders linked to `branch`, as stored, read with one Git call. A value with newlines counts
---as one link per line, and a lone empty value as none. A folder, or the folder of a source, outside the artifacts of
---the checkout's project, both as written and after resolving symlinks, is left out, so a checkout outside every
---project has no links. One inside only after resolving symlinks is respelled under those artifacts.
---@param checkout string
---@param branch string
---@return string[] sources
---@return string[] folders
function M.link_values(checkout, branch)
	local project = linking_project(checkout)
	if not project then
		return {}, {}
	end
	local root = M.project_artifacts(project)
	local pattern = "\\.neoterm-artifact(s|-source)$"
	local output, code = discovery.system({ "git", "-C", checkout, "config", "--local", "--null", "--get-regexp", pattern })
	if code ~= 0 then
		return {}, {}
	end
	local function values(name)
		local result = {}
		for record in output:gmatch("[^\1]+") do
			local key, value = record:match("^([^\n]*)\n?(.*)$")
			if key == "branch." .. branch .. "." .. name then
				table.insert(result, value)
			end
		end
		local text = table.concat(result, "\n")
		return text == "" and {} or vim.split(text, "\n", { plain = true })
	end
	local function source_inside(source)
		local path = vim.fs.normalize(vim.fs.abspath(source))
		local parent = vim.fs.dirname(path)
		local folder = inside(root, parent)
		if folder == parent then
			return source
		end
		return folder and vim.fs.joinpath(folder, vim.fs.basename(path))
	end
	local function folder_inside(folder)
		return inside(root, folder)
	end
	return vim.iter(values("neoterm-artifact-source")):map(source_inside):totable(),
		vim.iter(values("neoterm-artifacts")):map(folder_inside):totable()
end

local function branch_links(checkout, branch)
	if not branch then
		return {}, {}
	end
	local sources, folders = M.link_values(checkout, branch)
	return unique_locations(sources), unique_locations(folders)
end

local function links(checkout)
	return branch_links(checkout, M.current_branch(checkout))
end

local link_writes = {}

---The revision of successful artifact link writes in this project in this Neovim session.
function M.link_revision(project)
	local writes = link_writes[project]
	return writes and writes.revision or 0
end

function M.link(checkout, folder, source)
	local project = assert(M.project(checkout), "Checkout must belong to a project")
	assert(
		vim.fs.relpath(M.project_artifacts(project), vim.fs.abspath(folder)) ~= nil,
		"Artifact link must stay inside its project"
	)
	assert(
		source == nil or vim.fs.dirname(vim.fs.abspath(source)) == vim.fs.abspath(folder),
		"Artifact source must be inside its folder"
	)
	local branch = assert(M.current_branch(checkout), "Artifact checkout must have a branch")
	local key = "branch." .. branch .. (source and ".neoterm-artifact-source" or ".neoterm-artifacts")
	local value = vim.fs.abspath(source or folder)
	local sources, folders = M.link_values(checkout, branch)
	for _, existing in ipairs(source and sources or folders) do
		if location_key(existing) == location_key(value) then
			return
		end
	end
	local output = vim.fn.system({ "git", "-C", checkout, "config", "--local", "--add", key, value })
	assert(vim.v.shell_error == 0, "Failed to link checkout to artifacts: " .. vim.trim(output))
	local writes = link_writes[project] or { revision = 0, branches = {} }
	writes.revision = writes.revision + 1
	writes.branches[branch] = writes.revision
	link_writes[project] = writes
end

function M.folders(project, branch)
	local root = M.project_artifacts(project)
	if M.is_default(branch) then
		return { root }
	end
	local folders = {}
	if M.is_directory(root) then
		for path, kind in vim.fs.dir(root, { depth = math.huge }) do
			local full = vim.fs.joinpath(root, path)
			if kind == "directory" and M.source(vim.fs.joinpath(full, "task.md")).branch == branch then
				table.insert(folders, full)
			elseif kind == "file" then
				local source = M.source(full)
				if vim.tbl_contains(M.branches(source), branch) then
					table.insert(folders, source.folder)
				end
			end
		end
	end
	return unique_locations(folders)
end

function M.artifact_folders(checkout)
	local project = M.project(checkout)
	if not project then
		return {}
	end
	local sources, folders = links(checkout)
	for _, source in ipairs(sources) do
		table.insert(folders, vim.fs.dirname(source))
	end
	if #folders > 0 then
		return unique_locations(folders)
	end
	return M.folders(project, M.current_branch(checkout))
end

local function same_task(left, right)
	local a, b = M.source(left), M.source(right)
	return a.folder == b.folder and a.branch == b.branch and a.identifier == b.identifier
end

function M.preferred_folder(checkout)
	local project = M.project(checkout)
	if not project then
		return nil, false
	end
	local root = M.project_artifacts(project)
	local selected, depth = root, -1
	for _, folder in ipairs(M.artifact_folders(checkout)) do
		if M.is_directory(folder) then
			local relative = assert(vim.fs.relpath(root, folder), "Artifact folder must stay inside its project")
			local count = relative == "." and 0 or #vim.split(relative, "/", { plain = true, trimempty = true })
			if count > depth then
				selected, depth = folder, count
			end
		end
	end
	return selected, depth >= 0
end

function M.artifact_files(checkout)
	local sources, linked_folders = links(checkout)
	local branch = M.current_branch(checkout)
	local files = {}
	for _, folder in ipairs(M.artifact_folders(checkout)) do
		if M.is_directory(folder) then
			for path, kind in vim.fs.dir(folder, { depth = math.huge }) do
				if kind == "file" then
					local file = vim.fs.joinpath(folder, path)
					local matches = #sources == 0
						and #linked_folders == 0
						and (M.is_default(branch) or vim.tbl_contains(M.branches(M.source(file)), branch))
					for _, source in ipairs(sources) do
						matches = matches or same_task(source, file)
					end
					for _, linked in ipairs(linked_folders) do
						matches = matches or vim.fs.relpath(linked, file) ~= nil
					end
					if matches then
						table.insert(files, file)
					end
				end
			end
		end
	end
	return unique_locations(files)
end

---@param path string
---@return boolean
function M.is_task_file(path)
	local name = vim.fs.basename(path)
	return name == "task.md" or name:match("^.+%.task%.md$") ~= nil
end

---The only task file linked to the non-default branch of `checkout`, a checkout under the projects directory; nil when there is none or several.
---@param checkout string
---@return string?
function M.checkout_task(checkout)
	if not vim.fs.relpath(dirs.projects, checkout) or M.is_default(M.current_branch(checkout)) then
		return nil
	end
	local matches = vim.tbl_filter(M.is_task_file, M.artifact_files(checkout))
	return #matches == 1 and matches[1] or nil
end

---Whether `project` is a repository directly under the projects directory, with no branch directory, so it has no
---layout to fork into.
---@param project string
---@return boolean
function M.is_direct_repo(project)
	local root = vim.fs.joinpath(dirs.projects, project)
	if discovery.stat(vim.fs.joinpath(root, ".git")) == nil then
		return false
	end
	for _, branch in ipairs(config.default_branches) do
		if M.is_directory(M.checkout(project, branch)) then
			return false
		end
	end
	return true
end

---Project whose direct repository root is `path` (see `is_direct_repo`), or nil.
---@param path string
---@return string?
function M.direct_project(path)
	local parts = parts_under(dirs.projects, path)
	if not parts or #parts ~= 1 then
		return nil
	end
	local project = parts[1]
	return M.is_direct_repo(project) and project or nil
end

---Notify an error explaining why `project` cannot fork when it is a direct repository (see `is_direct_repo`).
---@param project string?
---@return boolean refused
function M.refuse_direct(project)
	if not (project and M.is_direct_repo(project)) then
		return false
	end
	vim.notify(
		string.format(
			"Project %s is a repository directly under the projects directory; forking needs a branch directory",
			project
		),
		vim.log.levels.ERROR
	)
	return true
end

function M.default_checkout(project)
	for _, branch in ipairs(config.default_branches) do
		local path = M.checkout(project, branch)
		if M.is_directory(path) then
			return path
		end
	end
	local root = vim.fs.joinpath(dirs.projects, project)
	return M.is_directory(root) and root or nil
end

---The default checkout of `project`, or the directory it would be created in when it has none.
---@param project string
---@return string
function M.expected_checkout(project)
	return M.default_checkout(project) or M.checkout(project, M.default_branch(project))
end

---Working tree of `project`: that of its first default branch that has one, else the project directory when it is one.
---@param project string
---@return string?
function M.default_working_tree(project)
	for _, branch in ipairs(config.default_branches) do
		local checkout = M.checkout(project, branch)
		if M.is_checkout(checkout) then
			return checkout
		end
	end
	local root = vim.fs.joinpath(dirs.projects, project)
	return M.is_checkout(root) and root or nil
end

local function checkouts(path, get_links)
	path = vim.fs.abspath(path)
	local parts = parts_under(dirs.artifacts, path)
	if not parts or not parts[1] then
		return {}
	end
	local project = parts[1]
	local root = vim.fs.joinpath(dirs.projects, project)
	local directory = M.is_directory(path)
	local names = {}
	if directory then
		names = M.folder_branches(path)
	else
		names = M.branches(M.source(path))
	end
	local candidates = {}
	if M.is_directory(root) then
		for name, kind in discovery.dir(root) do
			if kind == "directory" then
				local checkout = vim.fs.joinpath(root, name)
				local sources, folders = get_links(checkout)
				local matches = #sources == 0 and #folders == 0 and vim.tbl_contains(names, name)
				for _, source in ipairs(sources) do
					matches = matches
						or (directory and vim.fs.relpath(path, source) ~= nil)
						or (not directory and same_task(source, path))
				end
				for _, folder in ipairs(folders) do
					matches = matches or vim.fs.relpath(folder, path) ~= nil
				end
				if matches then
					table.insert(candidates, checkout)
				end
			end
		end
	end
	if #candidates > 0 then
		return unique_locations(candidates)
	end
	for count = directory and #parts or #parts - 1, 3, -1 do
		local folder = vim.fs.joinpath(dirs.artifacts, unpack(parts, 1, count))
		for _, branch in ipairs(M.branches(M.source(vim.fs.joinpath(folder, "task.md")))) do
			local checkout = M.checkout(project, branch)
			if M.is_directory(checkout) then
				local sources, folders = get_links(checkout)
				if #sources == 0 and #folders == 0 then
					return { checkout }
				end
			end
		end
	end
	local fallback = M.default_checkout(project)
	return fallback and { fallback } or {}
end

function M.checkouts(path)
	return checkouts(path, links)
end

---The artifact sources and folders linked to the branch of each checkout, read once unless forgotten or invalidated.
---`forget` drops one checkout, or every checkout without an argument.
---@param current_branch? fun(checkout: string): string?
---@param track_writes? boolean Also invalidate entries when the branch or its link revision changes.
---@return { get: (fun(checkout: string): string[], string[]), forget: fun(checkout?: string) }
function M.link_cache(current_branch, track_writes)
	local cache = {}
	return {
		get = function(checkout)
			local entry = cache[checkout]
			if not entry or track_writes then
				local branch = (current_branch or M.current_branch)(checkout)
				local writes = track_writes and link_writes[M.project(checkout)]
				-- The config key is branch-specific, and worktrees can share their local Git config.
				local revision = branch and writes and writes.branches[branch] or 0
				if not entry or entry.branch ~= branch or entry.revision ~= revision then
					local sources, folders = branch_links(checkout, branch)
					entry = { sources = sources, folders = folders, branch = branch, revision = revision }
					cache[checkout] = entry
				end
			end
			return entry.sources, entry.folders
		end,
		forget = function(checkout)
			if checkout then
				cache[checkout] = nil
			else
				cache = {}
			end
		end,
	}
end

---A function giving the checkout under the projects directory that holds a directory: the directory below the project,
---except that in a direct repository it is one only when it has its own `.git` or no longer exists, as a removed
---worktree does, the project directory otherwise. Each project is checked for being a direct repository once, and each
---directory below a direct one once.
---@return fun(directory: string): string?
function M.checkout_locator()
	local direct, own_checkout = {}, {}
	return function(directory)
		local parts = parts_under(dirs.projects, directory)
		local project = parts and parts[1]
		if not project then
			return nil
		end
		if direct[project] == nil then
			direct[project] = M.is_direct_repo(project)
		end
		local child = parts[2] and vim.fs.normalize(M.checkout(project, parts[2]))
		if not direct[project] then
			return child
		end
		if child and own_checkout[child] == nil then
			own_checkout[child] = not vim.uv.fs_stat(child) or vim.uv.fs_stat(vim.fs.joinpath(child, ".git")) ~= nil
		end
		return own_checkout[child] and child or vim.fs.normalize(vim.fs.joinpath(dirs.projects, project))
	end
end

---Which of `task_folders` the links of a checkout select: for each source the nearest one above it, and every one
---inside a linked folder.
---@param sources string[]
---@param linked_folders string[]
---@param task_folders table<string, any> keyed by normalized task folder
---@return string[]
function M.linked_tasks(sources, linked_folders, task_folders)
	local selected = {}
	for _, source in ipairs(sources) do
		for parent in vim.fs.parents(source) do
			if task_folders[parent] then
				selected[parent] = true
				break
			end
		end
	end
	for _, folder in ipairs(linked_folders) do
		for task_folder in pairs(task_folders) do
			if vim.fs.relpath(folder, task_folder) then
				selected[task_folder] = true
			end
		end
	end
	return vim.tbl_keys(selected)
end

---`checkouts` for several paths, reading the links of each checkout once. With `track_writes`, reread them when
---the resolved branch or its link revision changes. `current_branch` can supply the caller's cached branch reads.
---@param current_branch? fun(checkout: string): string?
---@param track_writes? boolean
---@return fun(path: string): string[]
function M.checkout_resolver(current_branch, track_writes)
	local get_links = M.link_cache(current_branch, track_writes).get
	return function(path)
		return checkouts(path, get_links)
	end
end

---Branch and checkout lookups that read each checkout and each source once. With `track_writes`, a branch is read again
---once an artifact link was written in its project, and `checkouts` again for another `revision`.
---@param track_writes? boolean
---@return { current_branch: (fun(checkout: string): string?), checkouts: fun(source: string, revision?: integer): string[] }
function M.checkout_lookup(track_writes)
	local branches, sources = {}, {}
	local function current_branch(checkout)
		-- A link written through an alias can follow a branch switch in any checkout of this project.
		local revision = track_writes and M.link_revision(M.project(checkout)) or nil
		local entry = branches[checkout]
		if not entry or entry.revision ~= revision then
			entry = { branch = M.current_branch(checkout), revision = revision }
			branches[checkout] = entry
		end
		return entry.branch
	end
	local resolve = M.checkout_resolver(current_branch, track_writes)
	return {
		current_branch = current_branch,
		checkouts = function(source, revision)
			local entry = sources[source]
			if not entry or entry.revision ~= revision then
				entry = { checkouts = resolve(source), revision = revision }
				sources[source] = entry
			end
			return entry.checkouts
		end,
	}
end

return M
