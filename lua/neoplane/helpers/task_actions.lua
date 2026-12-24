local M = {}

---Open the most recently used file of the `candidates` matching `predicate`, else the `index.md` of `task`; with
---neither, do nothing.
---@param candidates table[] indexed tasks
---@param predicate fun(task: table): boolean?
---@param task table?
function M.open(candidates, predicate, task)
	local latest = require("neoplane.terms.artifacts.tasks").latest(candidates, predicate)
	local file_windows = require("neoplane.helpers.file_windows")
	if latest then
		file_windows.open(latest.path, latest.bufnr)
	elseif task then
		file_windows.open(vim.fs.joinpath(task.cwd, "index.md"))
	end
end

---Call `action` with the task of `row`, or warn when the row is not a task.
---@param row table?
---@param action fun(task: table)
function M.on_task(row, action)
	if not (row and row.task) then
		return vim.notify("No task under cursor", vim.log.levels.WARN)
	end
	action(row.task)
end

local function delete_task_buffers(task)
	local delete_buffer = require("neoplane.helpers.delete_buffer")
	local task_dir = vim.fs.normalize(task.cwd) .. "/"
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local path = vim.fs.normalize(vim.api.nvim_buf_get_name(bufnr))
		local belongs_to_task = task.flat and task.files[path] or (path ~= "" and vim.startswith(path .. "/", task_dir))
		if belongs_to_task then
			delete_buffer(bufnr)
		end
	end
end

local function has_subtasks(task)
	return vim.tbl_contains(require("neoplane.terms.artifacts.tasks").get(), function(other)
		return #other.parts > #task.parts and vim.deep_equal(vim.list_slice(other.parts, 1, #task.parts), task.parts)
	end, { predicate = true })
end

local function delete_task(task, deleted)
	if not task.flat and has_subtasks(task) then
		return vim.notify(
			string.format("Cannot delete task %s: it has subtasks", table.concat(task.parts, "/")),
			vim.log.levels.WARN
		)
	end
	require("neoplane.helpers.confirm")(
		string.format("Delete task %s?", table.concat(task.parts, "/")),
		function(confirmed)
			if not confirmed then
				return
			end
			delete_task_buffers(task)
			local target = task.flat and task.path or task.cwd
			local flags = task.flat and nil or "rf"
			assert(vim.fn.delete(target, flags) == 0, "Failed to delete artifact task: " .. target)
			deleted()
		end
	)
end

local function create_task(row)
	local artifacts = require("neoplane.config").dirs.artifacts
	local directory = row.folder
	if row.task then
		directory = row.task.flat and vim.fs.dirname(row.task.path) or row.task.cwd
	elseif row.parts and #row.parts > 0 then
		directory = vim.fs.joinpath(artifacts, unpack(row.parts))
	end
	if not directory then
		return
	end
	if vim.fs.relpath(artifacts, directory) == "." then
		return vim.notify("Cannot create a task outside a project", vim.log.levels.WARN)
	end
	directory = require("neoplane.terms.artifacts.paths").task_directory(directory)
	local project_root = require("neoplane.terms.artifacts.cwd").resolve(directory)
	local status = require("neoplane.terms.artifacts.statuses").order()[row.status] and row.status or nil
	require("neoplane.prompts").run(
		require("neoplane.helpers.prompt").create_task(false, directory, project_root, status),
		"task"
	)
end

---Panel operations shared by the task and auto panels, acting on the row under the cursor. A row holds its `task`
---when it is one; otherwise `create` uses its `parts`, a path below the artifacts directory, or else its `folder`.
---`create` gives the new task the row's `status` when that is an enabled status.
---@param cursor_row fun(): table?
---@param deleted fun() called once `delete` has removed a task
---@return table<string, fun()>
function M.operations(cursor_row, deleted)
	local function on_task(action)
		M.on_task(cursor_row(), action)
	end
	local function block_action(action, title)
		local row = cursor_row()
		require("neoplane.prompts").run(require("neoplane.helpers.prompt")[action](row and row.task), title)
	end
	return {
		cancel = function()
			on_task(function(task)
				require("neoplane.helpers.prompt").create_artifact_file("cancellation.md", task)
			end)
		end,
		add_dependency = function()
			on_task(function(task)
				require("neoplane.helpers.frontmatter").add_dependency(task.path)
			end)
		end,
		update_status = function()
			on_task(function(task)
				require("neoplane.helpers.frontmatter").update_status(task.path)
			end)
		end,
		block = function()
			block_action("block_task", "Block")
		end,
		unblock = function()
			block_action("unblock_task", "Unblock")
		end,
		create = function()
			local row = cursor_row()
			if row then
				create_task(row)
			end
		end,
		delete = function()
			local row = cursor_row()
			if row and row.task then
				delete_task(row.task, deleted)
			end
		end,
	}
end

return M
