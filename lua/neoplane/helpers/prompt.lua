local M = {}

---A `read` for `prompts.run` inputs that opens an input term scoped to `cwd`.
---@param cwd string
---@return fun(prompt: string?, callback: fun(contents: string))
local function input_term(cwd, actions, deferred_submit)
	return function(prompt, callback)
		require("neoplane.terms").input({ prompt = prompt or "Task", cwd = cwd, on_submit = callback, actions = actions, deferred_submit = deferred_submit })
	end
end

function M.with_prompt(cb)
	return function(input, prompt)
		input(prompt, function(contents)
			cb(contents, prompt)
		end)
	end
end

---Title of a task input term: the prompt, then the repo and the scope of the task directory `target`.
---@param prompt string?
---@param target string
---@return string
local function task_title(prompt, target)
	local paths = require("neoplane.terms.artifacts.paths")
	local project = assert(paths.artifact_project(target), "Task directory must be inside artifacts directory")
	local scope =
		assert(vim.fs.relpath(paths.project_artifacts(project), target), "Task directory must be inside a project")
	return string.format("%s  ·  %s  ·  %s", prompt or "Task", paths.github_repo(project), scope)
end

---Cwd of a task input term: the default working tree of the project of the task directory `target`, else HOME.
---@param target string
---@return string
local function task_cwd(target)
	local paths = require("neoplane.terms.artifacts.paths")
	local project = assert(paths.artifact_project(target), "Task directory must be inside artifacts directory")
	return paths.default_working_tree(project) or vim.env.HOME
end

local function notify_not_created()
	vim.notify("The task was not created: the draft is kept", vim.log.levels.WARN)
end

---The `input` passes its continuation a function that deletes the selection, or `true` for the last visual selection.
---@param remove boolean? Delete the unchanged visual selection after the task has been created.
---@param directory string? Task directory; selected when absent.
---@param project_root string?
---@param status string? Status of the new task; selected when absent.
function M.create_task(remove, directory, project_root, status)
	return function(input, prompt)
		local artifact_cwd = require("neoplane.terms.artifacts.cwd")
		local harness = require("neoplane.harness")
		local root = project_root or artifact_cwd.context_dir() or vim.fs.root(0, ".git") or vim.uv.cwd()

		local function get_task(target)
			input(task_title(prompt, target), function(contents, delete_selection, finish)
				local submitted_target = target
				if remove and delete_selection == true then
					delete_selection = require("neoplane.prompts").track_last_selection()
				end
				local function create(selected_status)
					local on_finish = finish
					if remove and delete_selection then
						on_finish = function(success)
							if success then
								delete_selection()
							end
							if finish then finish(success) end
						end
					end
					harness.create_task(contents, submitted_target, selected_status, on_finish)
				end
				if status then
					return create(status)
				end
				local frontmatter = require("neoplane.helpers.frontmatter")
				vim.ui.select(frontmatter.statuses(), { prompt = "Select task status" }, function(selected_status)
					if selected_status == nil then
						if finish then
							notify_not_created()
							finish(false)
						end
						return
					end
					create(selected_status)
				end)
			end, input_term(task_cwd(target), {
				["<C-s>"] = function(set_prompt)
					local paths = require("neoplane.terms.artifacts.paths")
					local project = assert(paths.artifact_project(target))
					local project_dir = paths.project_artifacts(project)
					paths.select_scope(project, function(scope)
						local relative = assert(vim.fs.relpath(project_dir, target))
						local parts = vim.split(relative, "/", { plain = true, trimempty = true })
						parts[1] = scope
						target = vim.fs.joinpath(project_dir, unpack(parts))
						set_prompt(task_title(prompt, target))
					end)
				end,
			}, true), notify_not_created)
		end

		if directory then
			get_task(directory)
		else
			harness.select_artifact_directory(root, get_task)
		end
	end
end

local function select_task(task, callback)
	if task then
		return callback(task)
	end
	vim.ui.select(require("neoplane.task_panel").list_tasks(), {
		prompt = "Select task",
		format_item = function(item)
			return table.concat(item.parts, "/")
		end,
	}, callback)
end

function M.block_task(task)
	return function(input, prompt)
		select_task(task, function(selected)
			if not selected then
				return
			end
			input(prompt, function(contents)
				require("neoplane.terms.artifacts.blocks").block(selected, contents)
			end, input_term(selected.cwd))
		end)
	end
end

function M.unblock_task(task)
	return function(input, prompt)
		select_task(task, function(selected)
			if not selected then
				return
			end
			vim.ui.select(selected.block_reasons, { prompt = "Select block reason" }, function(reason)
				if not reason then
					return
				end
				input(prompt, function(contents)
					require("neoplane.terms.artifacts.blocks").unblock(selected, reason, contents)
				end, input_term(selected.cwd))
			end)
		end)
	end
end

---Checkout and artifact directory of `task`, or of the current checkout when `task` is absent. Returns both, or
---neither for a flat task, a refused current checkout, or a task for which `task_checkout` returns none.
---@param task table? Folder task of the task panel; a flat task is refused.
---@param flat_refusal string Error notified for a flat task.
---@param task_checkout fun(task: table): string? Checkout of `task`.
---@param refuse_current (fun(checkout: string): boolean)? Whether to refuse the current checkout.
---@return string? checkout
---@return string? directory
local function resolve_target(task, flat_refusal, task_checkout, refuse_current)
	if not task then
		local cwd = require("neoplane.terms.artifacts.cwd")
		local checkout = cwd.context_dir() or vim.fs.root(0, ".git") or vim.uv.cwd()
		if refuse_current and refuse_current(checkout) then
			return
		end
		local directory = cwd.for_checkout(checkout)
		if directory then
			return checkout, directory
		end
		return
	end
	if task.flat then
		vim.notify(flat_refusal, vim.log.levels.ERROR)
		return
	end
	local checkout = task_checkout(task)
	if not checkout then
		return
	end
	return checkout, task.cwd
end

---Prompt for text, then save it as `filename` in the artifact directory of `task`, or of the current checkout when
---`task` is absent.
---@param filename string A single file name; it must not already exist in the directory.
---@param task table? Folder task of the task panel; a flat task is refused.
function M.create_artifact_file(filename, task)
	assert(
		filename ~= "" and filename ~= "." and filename ~= ".." and not filename:find("/"),
		"filename must be a single file name"
	)
	local checkout, directory = resolve_target(task, "Flat tasks cannot have " .. filename, function(selected)
		return require("neoplane.terms.artifacts.cwd").resolve(selected.cwd)
			or assert(vim.uv.cwd(), "A working directory must exist")
	end)
	if not checkout then
		return
	end
	local path = vim.fs.joinpath(directory, filename)
	require("neoplane.prompts").run(function(input, prompt)
		input(prompt, function(contents)
			assert(vim.uv.fs_stat(path) == nil, path .. " already exists")
			vim.fn.mkdir(directory, "p")
			assert(vim.fn.writefile(vim.split(contents, "\n", { plain = true }), path) == 0, "Failed to write " .. path)
			vim.notify("Created " .. path, vim.log.levels.INFO)
		end, input_term(checkout))
	end, "Artifact " .. filename)
end

---After confirmation, mark a task mergeable at the commit checked out in its checkout: write that hash to
---`mergeable.txt` in the task's artifact directory. A skipped merge can be approved again at the same hash.
---Refuses with an error while the checkout is in a rebase.
---@param task table? Folder task of the task panel; the task of the current checkout when absent.
function M.mark_mergeable(task)
	local paths = require("neoplane.terms.artifacts.paths")
	local checkout, directory = resolve_target(task, "Flat tasks cannot be mergeable", function(selected)
		local worktree = paths.checkout(selected.project, paths.source(selected.path).branch)
		if paths.is_directory(worktree) then
			return worktree
		end
		vim.notify("No worktree " .. worktree, vim.log.levels.ERROR)
	end, function(current)
		return paths.refuse_direct(paths.direct_project(current))
	end)
	if not checkout then
		return
	end
	if paths.in_rebase(checkout) then
		vim.notify("Cannot mark mergeable during a rebase of " .. checkout, vim.log.levels.ERROR)
		return
	end
	local path = vim.fs.joinpath(directory, "mergeable.txt")
	local hash = require("neoplane.git").head(checkout)
	if vim.uv.fs_stat(path) and vim.trim(vim.fn.readfile(path)[1] or "") == hash then
		local task_path = vim.fs.joinpath(directory, "task.md")
		local state = require("neoplane.terms.artifacts.merge_queue").state({ path = task_path })
		if not state or state.state ~= "skipped" then
			vim.notify(path .. " already holds " .. hash, vim.log.levels.WARN)
			return
		end
	end
	require("neoplane.helpers.confirm")(
		"Mark current task as mergeable at " .. hash:sub(1, 7) .. "?",
		function(confirmed)
			if not confirmed then
				return
			end
			vim.fn.mkdir(directory, "p")
			require("neoplane.terms.artifacts.merge_queue").write_mergeable(path, hash)
			vim.notify("Created " .. path, vim.log.levels.INFO)
		end
	)
end

function M.sender(prefix)
	return function(input, prompt, new_agent, query)
		local terms = require("neoplane.terms")
		query = query or terms.resolve_put_query({ tag = "agent" }, { new = new_agent })
		input(prompt, function(contents)
			terms.put(query, (prefix or prompt) .. " " .. contents, { new = new_agent })
		end)
	end
end

return M
