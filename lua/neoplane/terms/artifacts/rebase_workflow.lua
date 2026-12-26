local M = {}

local system = require("neoplane.helpers.system")

---@class neoplane.RebaseOpts
---@field cwd string task worktree
---@field checkout_branch string task branch
---@field onto string local branch to rebase onto
---@field artifact_dir string

---@class neoplane.MergeOpts
---@field cwd string task worktree
---@field branch string task branch
---@field approved string commit the task branch must be at
---@field message string message of the commit the merge creates
---@field target_cwd string worktree with the merge target checked out
---@field target_branch string merge target
---@field artifact_dir string

local prompt = "Resolve all current Git rebase conflicts in this worktree. Preserve the changes intended by both branches"
	.. " and stage the resolutions. Do not commit, continue, abort or skip the rebase, change refs or worktrees, or push."
	.. " If you cannot resolve the conflicts, report the failure."

local exit_timeout_ms = 10000
local finishing = 0

vim.api.nvim_create_autocmd("VimLeavePre", {
	callback = function()
		vim.wait(exit_timeout_ms, function()
			return finishing == 0
		end, 10)
	end,
})

---Run `action`, which a normal exit of Neovim waits for, up to `exit_timeout_ms`. Raises without running it during an exit.
local function finish_before_exit(action)
	if vim.v.exiting ~= vim.NIL then
		error("Neovim is exiting", 0)
	end
	finishing = finishing + 1
	local ok, err = pcall(action)
	finishing = finishing - 1
	if not ok then
		error(err, 0)
	end
end

local function git_command(cwd, args)
	return vim.list_extend({ "git", "-C", cwd }, args)
end

local function git(cwd, args, opts)
	local result, err =
		vim.async.await(3, system, git_command(cwd, args), vim.tbl_extend("force", { text = true }, opts or {}))
	assert(result, err)
	return result
end

local function diagnostic(result)
	return vim.trim(vim.trim(result.stdout) .. "\n" .. vim.trim(result.stderr))
end

local function checked(cwd, args, opts)
	local result = git(cwd, args, opts)
	if result.code ~= 0 then
		error("git " .. table.concat(args, " ") .. " failed in " .. cwd .. ": " .. diagnostic(result), 0)
	end
	return vim.trim(result.stdout)
end

local function checked_out(cwd, branch)
	local result = git(cwd, { "symbolic-ref", "--quiet", "HEAD" })
	return result.code == 0 and vim.trim(result.stdout) == "refs/heads/" .. branch
end

local function head(cwd)
	return checked(cwd, { "rev-parse", "--verify", "HEAD" })
end

local function is_ancestor(cwd, commit, descendant)
	return git(cwd, { "merge-base", "--is-ancestor", commit, descendant }).code == 0
end

local function require_clean(cwd)
	local status = checked(cwd, { "--no-optional-locks", "status", "--porcelain", "--untracked-files=all" })
	if status ~= "" then
		error("Worktree is dirty: " .. cwd .. "\n" .. status, 0)
	end
end

local function require_ready(cwd, branch)
	if not checked_out(cwd, branch) then
		error("Expected " .. branch .. " checked out in " .. cwd, 0)
	end
	if require("neoplane.terms.artifacts.paths").in_rebase(cwd) then
		error("A rebase is already in progress in " .. cwd, 0)
	end
	require_clean(cwd)
end

---The command of the default agent that resolves the conflicts in `cwd`, once every configured middleware applied. Raises
---when that agent cannot run without a user.
---@param name? string
---@param cwd string
---@param artifact_dir string
---@return string[] cmd
---@return table<string, string>? env
local function agent_command(name, cwd, artifact_dir)
	local config = require("neoplane.config")
	local agent = vim.iter(config.agents or {}):find(function(candidate)
		return candidate.name == name
	end)
	if not agent then
		error("No default agent is configured to resolve the conflicts", 0)
	end
	local adapter = require("neoplane.agents." .. name)
	local options = agent.command or {}
	if not adapter.headless or options.cmd then
		error("The default agent " .. name .. " does not support resolving conflicts without a user", 0)
	end
	local git_dirs = vim.split(
		checked(cwd, { "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir" }),
		"\n",
		{ plain = true }
	)
	local item = vim.tbl_extend("force", { writable_dirs = adapter.writable_dirs }, options, {
		agent = name,
		cwd = cwd,
		artifact_dir = artifact_dir,
		git_dirs = git_dirs,
		prompt = prompt,
	})
	item.cmd = adapter.headless(item)
	for _, middleware in ipairs(config.middlewares) do
		local result, err = vim.async.await(function(done)
			local next_item = require("neoplane.middlewares." .. middleware)(item, done)
			if next_item then
				done(next_item)
			end
		end)
		if not result then
			error(err, 0)
		end
		item = result
	end
	local cmd = item.cmd
	if type(cmd) == "string" then
		cmd = { vim.o.shell, vim.o.shellcmdflag, cmd }
	end
	local ctx = { cwd = cwd, path = cwd, artifact_dir = artifact_dir }
	return cmd, require("neoplane.put.init").expand_values(item.env, ctx)
end

local function split_paths(output)
	return vim.split(output, "\0", { plain = true, trimempty = true })
end

---Paths with conflicts, relative to the root of the worktree at `cwd`.
local function unmerged(cwd)
	local output = checked(cwd, { "diff", "--name-only", "-z", "--diff-filter=U" })
	return split_paths(output)
end

---Raise unless the index has a resolution for each of `conflicted`, without the marker that ends a conflict with `commit`.
local function require_resolved(cwd, conflicted, commit)
	local left = unmerged(cwd)
	if #left > 0 then
		error("Unresolved conflicts remain in " .. cwd .. ":\n" .. table.concat(left, "\n"), 0)
	end
	local marker = "^>{7,} " .. checked(cwd, { "rev-parse", "--short", commit })
	local args = { "--literal-pathspecs", "grep", "--cached", "--name-only", "-E", "-e", marker, "--" }
	local marked = git(cwd, vim.list_extend(args, conflicted))
	if marked.code ~= 1 then
		error("Conflict markers were staged in " .. cwd .. ":\n" .. diagnostic(marked), 0)
	end
end

local function resolve_conflicts(cwd, artifact_dir, conflicted, console)
	local name = require("neoplane.agent_selection").default()
	local cmd, env = agent_command(name, cwd, artifact_dir)
	local function progress()
		return git(cwd, { "rev-parse", "HEAD", "REBASE_HEAD" }).stdout
	end
	local stopped_at = progress()
	console.write("Resolving conflicts with " .. name .. "\n")
	local code = console.run(cmd, { cwd = cwd, env = env })
	if code ~= 0 then
		error(name .. " failed to resolve the conflicts (exit code " .. code .. ")", 0)
	end
	if progress() ~= stopped_at then
		error(name .. " moved the rebase itself. Inspect " .. cwd .. " before resuming.", 0)
	end
	require_resolved(cwd, conflicted, "REBASE_HEAD")
end

---Commit that the rebase just run in `cwd` started from, given that HEAD moved.
local function rebase_origin(cwd)
	local path = checked(cwd, { "rev-parse", "--path-format=absolute", "--git-path", "rebase-merge/orig-head" })
	if vim.fn.filereadable(path) == 1 then
		return vim.fn.readfile(path)[1]
	end
	return checked(cwd, { "rev-parse", "--verify", "ORIG_HEAD" })
end

---Rebase `branch`, checked out in `cwd` at `from`, onto the commit `onto`. The default agent resolves the conflicts of each
---stop. Whatever fails, the rebase stays as it is in `cwd`.
---@return string rebased the resulting commit
local function rebase(cwd, branch, from, onto, artifact_dir, console)
	local function run(args)
		local env = { GIT_EDITOR = "true" }
		local command = git_command(cwd, { "-c", "rerere.autoupdate=false", "rebase" })
		return console.run(vim.list_extend(command, args), { cwd = cwd, env = env })
	end
	console.write("Rebasing " .. branch .. " onto " .. onto .. "\n")
	local code = run({ "--merge", "--no-autostash", "--no-update-refs", "--", onto })
	if head(cwd) ~= from and rebase_origin(cwd) ~= from then
		error(branch .. " moved while its rebase started, from " .. from, 0)
	end
	while code ~= 0 do
		local conflicted = unmerged(cwd)
		if #conflicted == 0 then
			error("The rebase stopped without conflicts to resolve in " .. cwd .. " (exit code " .. code .. ")", 0)
		end
		resolve_conflicts(cwd, artifact_dir, conflicted, console)
		code = run({ "--continue" })
	end
	require_ready(cwd, branch)
	local rebased = head(cwd)
	assert(is_ancestor(cwd, onto, rebased), "The rebase did not finish on " .. onto)
	return rebased
end

---Rebase a task worktree onto a local branch.
---@async
---@param opts neoplane.RebaseOpts
---@param console neoplane.WorkflowConsole
function M.rebase(opts, console)
	require_ready(opts.cwd, opts.checkout_branch)
	local onto = checked(opts.cwd, { "rev-parse", "--verify", "refs/heads/" .. opts.onto .. "^{commit}" })
	rebase(opts.cwd, opts.checkout_branch, head(opts.cwd), onto, opts.artifact_dir, console)
	console.write("Rebase completed.\n")
end

---Prepare the update of the HEAD of `cwd` and of the branch it names from `old` to `new`. Both refs stay locked until the
---returned function commits or aborts the update; it returns why Git could not commit it. Raises when HEAD is not at `old`.
---@return fun(commit: boolean): string?
local function lock_refs(cwd, old, new)
	local stdout, stderr = "", ""
	local code, on_prepared, on_exited
	local job = vim.fn.jobstart(git_command(cwd, { "update-ref", "-m", "neoplane: fast-forward", "--stdin" }), {
		on_stdout = function(_, data)
			stdout = stdout .. table.concat(data, "\n")
			if on_prepared and stdout:find("prepare: ok\n", 1, true) then
				local prepared = on_prepared
				on_prepared = nil
				prepared()
			end
		end,
		on_stderr = function(_, data)
			stderr = stderr .. table.concat(data, "\n")
		end,
		on_exit = function(_, exit_code)
			code = exit_code
			local waiting = on_prepared or on_exited
			if waiting then
				waiting()
			end
		end,
	})
	vim.async.await(function(done)
		on_prepared = done
		vim.fn.chansend(job, "start\nupdate HEAD " .. new .. " " .. old .. "\nprepare\n")
	end)
	if code then
		error("Could not lock the merge target at " .. old .. ", a fresh attempt is required:\n" .. vim.trim(stderr), 0)
	end
	return function(commit)
		if not code then
			vim.async.await(function(done)
				on_exited = done
				vim.fn.chansend(job, commit and "commit\n" or "abort\n")
				vim.fn.chanclose(job, "stdin")
			end)
		end
		return code ~= 0 and vim.trim(stderr) or nil
	end
end

---Take the lock that every Git command writing the index of `cwd` needs.
---@return string index
---@return string lock
local function lock_index(cwd)
	local index = checked(cwd, { "rev-parse", "--path-format=absolute", "--git-path", "index" })
	local lock = index .. ".lock"
	local fd, err = vim.uv.fs_open(lock, "wx", 420)
	if not fd then
		error("Could not lock the index of the merge target: " .. err, 0)
	end
	vim.uv.fs_close(fd)
	return index, lock
end

---@class neoplane.TreeChange
---@field status string `A`, `D`, `M` or `T`
---@field path string

---@return neoplane.TreeChange[]
local function tree_changes(cwd, from, to)
	local output = checked(cwd, { "diff-tree", "-r", "--no-renames", "--name-status", "-z", from, to })
	local changes = {}
	for status, path in output:gmatch("(%a)%z([^%z]+)%z") do
		table.insert(changes, { status = status, path = path })
	end
	return changes
end

local function index_env(index)
	return { env = { GIT_INDEX_FILE = index } }
end

---Files of `cwd` that `index` does not have, where `changes` adds one.
---@return string[]
local function obstructions(cwd, changes, index)
	local present = {}
	for _, change in ipairs(changes) do
		if change.status == "A" then
			local parent = vim.iter(vim.fs.parents(change.path)):find(function(dir)
				local stat = vim.uv.fs_lstat(vim.fs.joinpath(cwd, dir))
				return stat and stat.type ~= "directory"
			end)
			if parent or vim.uv.fs_lstat(vim.fs.joinpath(cwd, change.path)) then
				table.insert(present, parent or change.path)
			end
		end
	end
	if #present == 0 then
		return {}
	end
	local args = { "--literal-pathspecs", "ls-files", "--others", "-z", "--" }
	return split_paths(checked(cwd, vim.list_extend(args, present), index_env(index)))
end

---Files of `cwd` that are missing or differ from `index`, whose stat data it refreshes.
---@return table<string, true>
local function differing(cwd, index)
	checked(cwd, { "update-index", "-q", "--refresh" }, index_env(index))
	local output = checked(cwd, { "diff-files", "--name-only", "--ignore-submodules=all", "-z" }, index_env(index))
	local paths = {}
	for _, path in ipairs(split_paths(output)) do
		paths[path] = true
	end
	return paths
end

---Undo what an update of the files of `cwd` by `changes`, up to `new`, wrote so far. Only a path that is missing or holds
---what `new` has is touched, so what others wrote meanwhile stays. When Git cannot compare the files, only the missing ones
---are. Raises with the paths that still differ from `before`, the index from before the update, or that Git cannot compare
---with it. `scratch` is a path for a temporary index.
local function put_back(cwd, changes, new, before, scratch)
	local function absolute(change)
		return vim.fs.joinpath(cwd, change.path)
	end
	local compared, foreign = pcall(function()
		assert(vim.uv.fs_copyfile(before, scratch))
		checked(cwd, { "read-tree", "--no-recurse-submodules", "-i", "-m", new }, index_env(scratch))
		return differing(cwd, scratch)
	end)
	for _, change in ipairs(changes) do
		local written = compared and change.status ~= "D" and not foreign[change.path]
		if written and not vim.uv.fs_unlink(absolute(change)) then
			vim.uv.fs_rmdir(absolute(change))
		end
		if change.status == "A" then
			for dir in vim.fs.parents(change.path) do
				if dir == "." or not vim.uv.fs_rmdir(vim.fs.joinpath(cwd, dir)) then
					break
				end
			end
		end
	end
	local missing = vim.iter(changes)
		:filter(function(change)
			return change.status ~= "A" and not vim.uv.fs_lstat(absolute(change))
		end)
		:map(function(change)
			return change.path
		end)
		:totable()
	local function check_out(paths)
		local opts = index_env(before)
		opts.stdin = table.concat(paths, "\0")
		return git(cwd, { "checkout-index", "-z", "--stdin" }, opts).code == 0
	end
	if #missing > 0 and not check_out(missing) then
		for _, path in ipairs(missing) do
			if not vim.uv.fs_lstat(vim.fs.joinpath(cwd, path)) then
				check_out({ path })
			end
		end
	end
	local left = obstructions(cwd, changes, before)
	local problem = "these differ from before the update"
	local verified, differs = pcall(differing, cwd, before)
	if not verified then
		local comparison_error = differs
		problem = comparison_error .. "\nthese may differ from before the update"
		differs = {}
		for _, change in ipairs(changes) do
			local restored = vim.tbl_contains(missing, change.path) and vim.uv.fs_lstat(absolute(change))
			differs[change.path] = change.status ~= "A" and not restored
		end
	end
	for _, change in ipairs(changes) do
		if differs[change.path] then
			table.insert(left, change.path)
		end
	end
	if #left > 0 then
		error(problem .. ":\n" .. table.concat(left, "\n"), 0)
	end
end

---Fast-forward `branch` from `old` to `new` with its checkout `cwd`, or raise and leave both as they were.
---The index and both refs are locked before the branch, its commit and the files are checked, until the refs moved. So no
---Git command can switch branch, commit or stage meanwhile. The files are updated before the refs move: `read-tree` refuses
---to replace a tracked one that changed since the check, but replaces an ignored one without notice, hence `obstructions`.
---The files are put back when that or anything later fails.
local function fast_forward(cwd, branch, old, new)
	local index, lock = lock_index(cwd)
	local directory = index .. ".neoplane-" .. vim.uv.hrtime()
	local staged, before = directory .. "/staged", directory .. "/before"
	local settle, changes
	local published = false
	local ok, err = pcall(function()
		assert(vim.uv.fs_mkdir(directory, 448))
		settle = lock_refs(cwd, old, new)
		if not checked_out(cwd, branch) then
			error(
				"The merge target "
					.. branch
					.. " is not checked out in "
					.. cwd
					.. " any more, a fresh attempt is required",
				0
			)
		end
		require_clean(cwd)
		if new ~= old then
			local planned = tree_changes(cwd, old, new)
			assert(vim.uv.fs_copyfile(index, before))
			assert(vim.uv.fs_copyfile(index, staged))
			checked(cwd, { "update-index", "-q", "--refresh" }, index_env(staged))
			local obstructed = obstructions(cwd, planned, staged)
			if #obstructed > 0 then
				error(
					"The merge would overwrite files that "
						.. cwd
						.. " does not track:\n"
						.. table.concat(obstructed, "\n"),
					0
				)
			end
			changes = planned
			checked(cwd, { "read-tree", "--no-recurse-submodules", "-m", "-u", old, new }, index_env(staged))
			local comparison = { "diff", "--quiet", "--no-ext-diff", "--ignore-submodules=all", new, "--" }
			if git(cwd, comparison, index_env(staged)).code ~= 0 then
				error("Files changed in " .. cwd .. " during the update, a fresh attempt is required", 0)
			end
			assert(vim.uv.fs_rename(staged, index))
			published = true
		end
		local refused = settle(true)
		settle = nil
		if refused then
			error("Could not move " .. branch .. ": " .. refused, 0)
		end
	end)
	if not ok and changes then
		local restored, restore_error = pcall(function()
			if published then
				assert(vim.uv.fs_copyfile(before, staged))
				assert(vim.uv.fs_rename(staged, index))
			end
			put_back(cwd, changes, new, before, directory .. "/scratch")
		end)
		if not restored then
			err = err .. "\nCould not put back the files of " .. cwd .. ": " .. restore_error
		end
	end
	if settle then
		settle(false)
	end
	vim.fn.delete(directory, "rf")
	vim.uv.fs_unlink(lock)
	if not ok then
		error(err, 0)
	end
end

---Merge a task into its merge target as one commit, or as none when the task changes nothing. Whatever fails before the
---target moves leaves the target as it was, and the progress in the task worktree. An exit of Neovim waits for the update of
---the target and for `record`, called with the resulting commit once the target moved.
---@async
---@param opts neoplane.MergeOpts
---@param console neoplane.WorkflowConsole
---@param record fun(commit: string)
---@return string commit where the merge target is left
function M.merge(opts, console, record)
	require_ready(opts.cwd, opts.branch)
	require_ready(opts.target_cwd, opts.target_branch)
	local tip = head(opts.target_cwd)
	if head(opts.cwd) ~= opts.approved then
		error("The task moved since its merge was approved at " .. opts.approved, 0)
	end
	local rebased = rebase(opts.cwd, opts.branch, opts.approved, tip, opts.artifact_dir, console)
	checked(opts.cwd, { "update-ref", "-m", "neoplane: squash", "HEAD", tip, rebased })
	local result = tip
	local function tree(commit)
		return checked(opts.cwd, { "rev-parse", "--verify", commit .. "^{tree}" })
	end
	if tree(rebased) == tree(tip) then
		console.write("No changes to merge.\n")
	else
		console.write("Committing the task in " .. opts.cwd .. "\n")
		local code = console.run(git_command(opts.cwd, { "commit", "-m", opts.message }), { cwd = opts.cwd })
		if code ~= 0 then
			error("The commit failed (exit code " .. code .. "). The changes stay staged in " .. opts.cwd, 0)
		end
		result = head(opts.cwd)
		if checked(opts.cwd, { "rev-list", "--parents", "-1", result }) ~= result .. " " .. tip then
			error("The task is not one commit on " .. tip, 0)
		end
	end
	finish_before_exit(function()
		fast_forward(opts.target_cwd, opts.target_branch, tip, result)
		console.write("Merged " .. result .. " into " .. opts.target_branch .. "\n")
		record(result)
	end)
	return result
end

local function config_value(cwd, key)
	local result = git(cwd, { "config", "--get", key })
	return result.code == 0 and vim.trim(result.stdout) or nil
end

---@class neoplane.TaskRemote
---@field name string
---@field upstream? string ref that the task branch tracks there
---@field shared boolean whether the merge target tracks the ref named as the task branch
---@field history string[] commits the local task branch was at

---The remote of the task branch, else `origin`. Nil without a remote.
---@return neoplane.TaskRemote?
local function task_remote(opts)
	local own = "refs/heads/" .. opts.branch
	local name = config_value(opts.cwd, "branch." .. opts.branch .. ".remote")
	local upstream = config_value(opts.cwd, "branch." .. opts.branch .. ".merge")
	if not name or name == "." then
		if git(opts.cwd, { "remote", "get-url", "origin" }).code ~= 0 then
			return nil
		end
		name, upstream = "origin", nil
	end
	return {
		name = name,
		upstream = upstream,
		shared = own == config_value(opts.cwd, "branch." .. opts.target_branch .. ".merge"),
		history = vim.split(checked(opts.cwd, { "reflog", "show", "--format=%H", own, "--" }), "\n", { plain = true }),
	}
end

---Delete the remote branch named as the merged task. An upstream of the task branch with another name stays, and so does the
---branch that the merge target tracks. Raises when the branch has commits the task never had.
---@param opts neoplane.MergeOpts
---@param remote neoplane.TaskRemote
---@param keep fun(ref: string, reason: string) called with each ref that stays
local function delete_remote(opts, remote, keep)
	local cwd = opts.target_cwd
	local ref = "refs/heads/" .. opts.branch
	if remote.upstream and remote.upstream ~= ref then
		keep(remote.upstream, "which is not named as the task branch")
	end
	if remote.shared then
		return keep(ref, "the remote branch of the merge target")
	end
	local unattended = {
		detach = true,
		env = { GIT_TERMINAL_PROMPT = "0", GIT_ASKPASS = "", SSH_ASKPASS_REQUIRE = "never" },
	}
	local found = checked(cwd, { "ls-remote", "--heads", "--", remote.name, ref }, unattended)
	if found == "" then
		return
	end
	local oid = found:match("^%x+")
	if not vim.tbl_contains(remote.history, oid) and not is_ancestor(cwd, oid, opts.approved) then
		error(remote.name .. " " .. ref .. " has commits that the task does not", 0)
	end
	local lease = "--force-with-lease=" .. ref .. ":" .. oid
	checked(cwd, { "push", lease, "--", remote.name, ":" .. ref }, unattended)
end

---Git directories of the submodules of the worktree at `cwd`, including those no longer checked out. Removing the worktree
---deletes them.
---@return table<string, true>
local function submodule_repositories(cwd)
	local repositories = {}
	local function scan(directory)
		for name, kind in vim.fs.dir(directory) do
			local path = vim.fs.joinpath(directory, name)
			if kind == "directory" and vim.uv.fs_stat(vim.fs.joinpath(path, "HEAD")) then
				repositories[path] = true
				scan(vim.fs.joinpath(path, "modules"))
			elseif kind == "directory" then
				scan(path)
			end
		end
	end
	scan(vim.fs.joinpath(checked(cwd, { "rev-parse", "--absolute-git-dir" }), "modules"))
	local command = "git rev-parse --absolute-git-dir"
	local checked_out = checked(cwd, { "submodule", "foreach", "--quiet", "--recursive", command })
	for _, repository in ipairs(vim.split(checked_out, "\n", { plain = true, trimempty = true })) do
		if not repositories[repository] then
			repositories[repository] = true
			scan(vim.fs.joinpath(repository, "modules"))
		end
	end
	return repositories
end

---Raise unless a forced removal of the worktree at `cwd`, which Git requires once it has submodules, loses nothing but
---ignored files, as any removal does: the worktree and its submodules must be clean, whatever the configuration hides, and
---every commit that a ref or reflog of `repositories` holds must be in one of their remote-tracking branches. Tags do not
---count, since a fetched one can be outside those branches.
local function require_disposable(cwd, repositories)
	local status = { "status", "--porcelain", "--untracked-files=all", "--ignore-submodules=none" }
	local command = "git " .. table.concat(status, " ")
	local changes = checked(cwd, status) .. checked(cwd, { "submodule", "foreach", "--quiet", "--recursive", command })
	if changes ~= "" then
		error("Worktree is dirty: " .. cwd .. "\n" .. changes, 0)
	end
	local own = { "rev-list", "--max-count=1", "--exclude=refs/tags/*", "--all", "--reflog", "--not", "--remotes" }
	for repository in pairs(repositories) do
		local command = { "--git-dir=" .. repository, "--work-tree=" .. cwd }
		local commit = checked(cwd, vim.list_extend(command, own))
		if commit ~= "" then
			error(repository .. " has commits that no remote branch has, such as " .. commit, 0)
		end
	end
end

---Remove the worktree and the local and remote branches of a task merged as `result`, without prompting. The branches stay
---when the worktree cannot be removed.
---@async
---@param opts neoplane.MergeOpts
---@param result string
---@param console neoplane.WorkflowConsole
---@return string[] failures one message for each thing that could not be removed
---@return string[] kept one message for each remote branch that stays on purpose
function M.cleanup(opts, result, console)
	local failures, kept = {}, {}
	local function attempt(what, action)
		local ok, value = pcall(action)
		if not ok then
			local failure = "Could not remove the " .. what .. ": " .. value
			table.insert(failures, failure)
			console.write(failure .. "\n")
		end
		return ok, value
	end
	local known, remote = attempt("remote task branch", function()
		return task_remote(opts)
	end)
	local removed = attempt("task worktree", function()
		if not checked_out(opts.cwd, opts.branch) or head(opts.cwd) ~= result then
			error(opts.cwd .. " moved since the merge", 0)
		end
		local done, refusal = pcall(checked, opts.target_cwd, { "worktree", "remove", "--", opts.cwd })
		if done then
			return
		end
		local listed, repositories = pcall(submodule_repositories, opts.cwd)
		if not listed or next(repositories) == nil then
			error(refusal, 0)
		end
		require_disposable(opts.cwd, repositories)
		checked(opts.target_cwd, { "worktree", "remove", "--force", "--", opts.cwd })
	end)
	if not removed then
		return failures, kept
	end
	attempt("local task branch", function()
		if checked(opts.target_cwd, { "rev-parse", "--verify", "refs/heads/" .. opts.branch }) ~= result then
			error(opts.branch .. " moved since the merge", 0)
		end
		checked(opts.target_cwd, { "branch", "-D", "--", opts.branch })
	end)
	if known and remote then
		attempt("remote task branch", function()
			delete_remote(opts, remote, function(ref, reason)
				local message = "Kept " .. remote.name .. " " .. ref .. ", " .. reason
				table.insert(kept, message)
				console.write(message .. "\n")
			end)
		end)
	end
	return failures, kept
end

return M
