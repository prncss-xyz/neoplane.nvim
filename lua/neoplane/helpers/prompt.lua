local M = {}

---A `read` for `prompts.run` inputs that opens an input term scoped to `cwd`.
---@param cwd string
---@return fun(prompt: string?, callback: fun(contents: string))
local function input_term(cwd, actions)
	return function(prompt, callback)
		require("neoplane.terms").input({ prompt = prompt or "Task", cwd = cwd, on_submit = callback, actions = actions })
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

function M.create_task(remove, directory, project_root)
	return function(input, prompt)
		local artifact_cwd = require("neoplane.terms.artifacts.cwd")
		local harness = require("neoplane.harness")
		local root = project_root or artifact_cwd.context_dir() or vim.fs.root(0, ".git") or vim.uv.cwd()

		local function get_task(target)
			input(task_title(prompt, target), function(contents, using_selection)
				local frontmatter = require("neoplane.helpers.frontmatter")
				vim.ui.select(frontmatter.statuses(), { prompt = "Select task status" }, function(status)
					if status == nil then
						return
					end
					if remove and using_selection then
						vim.cmd.normal({ 'gv"_d', bang = true })
					end
					harness.create_artifact(contents, "task.md", root, target, status)
				end)
			end, input_term(root, {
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
			}))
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

---Prompt for text, then save it as `filename` in the current artifact directory.
---@param filename string A single file name; it must not already exist in the directory.
function M.create_artifact_file(filename)
	assert(
		filename ~= "" and filename ~= "." and filename ~= ".." and not filename:find("/"),
		"filename must be a single file name"
	)
	local cwd = require("neoplane.terms.artifacts.cwd")
	local checkout = cwd.context_dir() or vim.fs.root(0, ".git") or vim.uv.cwd()
	local directory = cwd.for_checkout(checkout)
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

---After confirmation, mark the current task mergeable at the commit checked out in its checkout: write that hash
---to `mergeable.txt` in the task's artifact directory. Does nothing when the task is already mergeable at that hash.
function M.mark_mergeable()
	local cwd = require("neoplane.terms.artifacts.cwd")
	local checkout = cwd.context_dir() or vim.fs.root(0, ".git") or vim.uv.cwd()
	local paths = require("neoplane.terms.artifacts.paths")
	local direct = paths.direct_project(checkout)
	if direct then
		return vim.notify(paths.direct_repo_message(direct), vim.log.levels.ERROR)
	end
	local directory = cwd.for_checkout(checkout)
	local path = vim.fs.joinpath(directory, "mergeable.txt")
	local hash = require("neoplane.git").head(checkout)
	if vim.uv.fs_stat(path) and vim.trim(vim.fn.readfile(path)[1] or "") == hash then
		vim.notify(path .. " already holds " .. hash, vim.log.levels.WARN)
		return
	end
	require("neoplane.helpers.confirm")(
		"Mark current task as mergeable at " .. hash:sub(1, 7) .. "?",
		function(confirmed)
			if not confirmed then
				return
			end
			vim.fn.mkdir(directory, "p")
			assert(vim.fn.writefile({ hash }, path) == 0, "Failed to write " .. path)
			vim.notify("Created " .. path, vim.log.levels.INFO)
		end
	)
end

function M.sender(prefix)
	return function(input, prompt, new_agent, query)
		input(prompt, function(contents)
			require("neoplane.terms").put(
				query or { tag = "agent" },
				(prefix or prompt) .. " " .. contents,
				{ new = new_agent }
			)
		end)
	end
end

return M
