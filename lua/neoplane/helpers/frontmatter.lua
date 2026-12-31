local M = {}

-- Neovim can name a buffer below the resolved root rather than the configured artifacts directory.
local function artifact_roots()
	local dirs = require("neoplane.config").dirs
	local configured = dirs and dirs.artifacts
	local resolved = configured and vim.uv.fs_realpath(configured)
	return configured, resolved ~= configured and resolved or nil
end

local function task_file(path)
	local explicit = path ~= nil
	path = path or vim.api.nvim_buf_get_name(0)
	if path == "" then
		vim.notify("Buffer has no file", vim.log.levels.ERROR)
		return nil
	end
	path = vim.fs.abspath(path)
	local paths = require("neoplane.terms.artifacts.paths")
	local task
	local project = paths.artifact_project(path)
	if not explicit and not project then
		local configured, resolved = artifact_roots()
		local relative = resolved and vim.fs.relpath(resolved, path)
		if relative then
			path = vim.fs.joinpath(configured, relative)
			project = paths.artifact_project(path)
		end
	end
	if explicit then
		task = paths.is_task_file(path) and paths.task_owner(path) == path and path or nil
	elseif project and path ~= paths.project_artifacts(project) then
		task = paths.task_owner(path)
	else
		local checkout = vim.fs.root(path, ".git")
		task = checkout and paths.checkout_task(checkout)
	end
	if task then
		return task
	end
	vim.notify("No task file found for " .. path, vim.log.levels.ERROR)
end

---Apply `change` to the frontmatter of the markdown file `path`. A loaded buffer with unsaved changes (or the current buffer when `opts.edit_current`) is edited in place; otherwise the file is written and a loaded buffer reloaded.
---@param path string
---@param change fun(frontmatter: table)
---@param opts { edit_current: boolean? }?
function M.update(path, change, opts)
	local yaml = require("neoplane.yaml")
	path = vim.fs.abspath(path)
	local configured, resolved = artifact_roots()
	local relative = resolved and vim.fs.relpath(configured, path)
	local resolved_name = relative and vim.fs.joinpath(resolved, relative)
	local bufnr
	for _, candidate in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(candidate) then
			local name = vim.api.nvim_buf_get_name(candidate)
			if name == path then
				bufnr = candidate
				break
			elseif name == resolved_name then
				bufnr = candidate
			end
		end
	end
	if
		bufnr and (vim.bo[bufnr].modified or (opts and opts.edit_current and bufnr == vim.api.nvim_get_current_buf()))
	then
		local frontmatter = yaml.read(bufnr)
		change(frontmatter)
		return yaml.write(bufnr, frontmatter)
	end
	local frontmatter = yaml.read_file(path)
	change(frontmatter)
	yaml.write_file(path, frontmatter)
	if bufnr then
		vim.api.nvim_buf_call(bufnr, function()
			vim.cmd("silent edit!")
		end)
	end
end

---@param task_path string? Task file to add the dependency to; the task of the current buffer when absent.
function M.add_dependency(task_path)
	local source = task_file(task_path)
	if not source then
		return
	end
	local tasks = require("neoplane.task_panel").list_tasks()
	local artifacts = require("neoplane.config").dirs.artifacts
	local project_root = vim.fs.root(artifacts, ".git") or artifacts
	local function dependency_name(task)
		return table.concat(task.parts, "/")
	end
	vim.ui.select(tasks, {
		prompt = "Select dependency",
		format_item = dependency_name,
	}, function(task)
		local paths = require("neoplane.terms.artifacts.paths")
		if not task or not paths.task_exists(source) or not paths.task_exists(task.path) then
			return
		end

		local source_dir = vim.fs.dirname(source)
		local relative = vim.fs.relpath(source_dir, task.path)
		local project_relative = vim.fs.relpath(project_root, task.path)
		local home_relative = vim.fs.relpath(vim.uv.os_homedir(), task.path)
		local dependency
		if relative and relative ~= ".." and not vim.startswith(relative, "../") then
			dependency = "./" .. relative
		elseif project_relative then
			dependency = project_relative
		elseif home_relative then
			dependency = "~/" .. home_relative
		else
			dependency = task.path
		end
		M.update(source, function(frontmatter)
			local dependencies = frontmatter.dependencies
			if type(dependencies) == "string" then
				dependencies = { dependencies }
			elseif type(dependencies) ~= "table" or not vim.islist(dependencies) then
				dependencies = {}
			end
			table.insert(dependencies, dependency)
			frontmatter.dependencies = dependencies
		end, { edit_current = true })
	end)
end

function M.statuses()
	return require("neoplane.terms.artifacts.statuses").names()
end

---@param task_path string? Task file to update; the task of the current buffer when absent.
function M.update_status(task_path)
	local task = task_file(task_path)
	if not task then
		return
	end
	local remove = "REMOVE"
	local statuses = M.statuses()
	table.insert(statuses, remove)
	vim.ui.select(statuses, { prompt = "Select status" }, function(choice)
		if choice == nil or not require("neoplane.terms.artifacts.paths").task_exists(task) then
			return
		end
		M.update(task, function(frontmatter)
			if choice == remove then
				frontmatter.status = nil
			else
				frontmatter.status = choice
			end
		end, { edit_current = true })
	end)
end

function M.toggle_step_approval()
	local path = vim.api.nvim_buf_get_name(0)
	if not vim.endswith(path, ".md") then
		vim.notify("Current buffer is not a Markdown file", vim.log.levels.ERROR)
		return
	end
	if not require("neoplane.terms.artifacts.commands").has_step_source(path) then
		vim.notify("Current file does not match a configured step source", vim.log.levels.ERROR)
		return
	end
	M.update(path, function(frontmatter)
		frontmatter.approved = frontmatter.approved ~= true
	end, { edit_current = true })
end

return M
