local M = {}

---The task file a buffer path stands for: the file itself when it is a task file, the `task.md` beside a file in the artifacts directory, or the task associated to the checkout of a file in a repo.
---@param path string
---@return string? task
---@return string? error
local function find_task(path)
	if path == "" then
		return nil, "Buffer has no file"
	end
	path = vim.fs.abspath(path)
	local paths = require("neoplane.terms.artifacts.paths")
	if paths.is_task_file(path) then
		return path
	end
	local task
	if vim.fs.relpath(require("neoplane.config").dirs.artifacts, path) then
		task = vim.fs.joinpath(vim.fs.dirname(path), "task.md")
		task = vim.fn.filereadable(task) == 1 and task or nil
	else
		local checkout = vim.fs.root(path, ".git")
		task = checkout and paths.checkout_task(checkout)
	end
	if task then
		return task
	end
	return nil, "No task file found for " .. path
end

---@return string? task
local function current_task()
	local task, err = find_task(vim.api.nvim_buf_get_name(0))
	if not task then
		vim.notify(err, vim.log.levels.ERROR)
	end
	return task
end

---Apply `change` to the frontmatter of the markdown file `path`. A loaded buffer with unsaved changes (or the current buffer when `opts.edit_current`) is edited in place; otherwise the file is written and a loaded buffer reloaded.
---@param path string
---@param change fun(frontmatter: table)
---@param opts { edit_current: boolean? }?
function M.update(path, change, opts)
	local yaml = require("neoplane.yaml")
	path = vim.fs.abspath(path)
	local bufnr
	for _, candidate in ipairs(vim.api.nvim_list_bufs()) do
		if vim.api.nvim_buf_is_loaded(candidate) and vim.api.nvim_buf_get_name(candidate) == path then
			bufnr = candidate
		end
	end
	if bufnr and (vim.bo[bufnr].modified or (opts and opts.edit_current and bufnr == vim.api.nvim_get_current_buf())) then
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
	local source = task_path or current_task()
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
		if task == nil then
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
	local task = task_path or current_task()
	if not task then
		return
	end
	local remove = "REMOVE"
	local statuses = M.statuses()
	table.insert(statuses, remove)
	vim.ui.select(statuses, { prompt = "Select status" }, function(choice)
		if choice == nil then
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

return M
