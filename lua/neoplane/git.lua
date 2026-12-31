local discovery = require("neoplane.helpers.discovery")
local M = {}

local config = require("neoplane.config")
local paths = require("neoplane.terms.artifacts.paths")
local system = require("neoplane.helpers.system")
local dirs = config.dirs
local projects = dirs.projects

---Run `command`; a command that cannot start fails like one that exits with an error.
local function run(command, callback)
	system(command, { text = true }, function(result, err)
		if not result then
			return callback(false, err)
		end
		callback(result.code == 0, result.code == 0 and result.stdout or result.stderr or result.stdout or "")
	end)
end

---The checkout at `worktree_path` as `file` was opened through, or else `worktree_path`. Git reports a resolved path,
---which can lie in a different project than the path the file was opened through.
---@param file string
---@param worktree_path string
---@return string
local function opened_checkout(file, worktree_path)
	local real_worktree = vim.uv.fs_realpath(worktree_path)
	return vim.iter(vim.fs.parents(file)):find(function(parent)
		return vim.uv.fs_realpath(parent) == real_worktree
	end) or worktree_path
end

local function add_worktree(repo_root, worktree_path, branch, default_branch, callback)
	run({ "git", "-C", repo_root, "fetch", "origin", branch }, function()
		run({ "git", "-C", repo_root, "rev-parse", "--verify", "origin/" .. branch }, function(remote_exists)
			local function add(branch_exists)
				local command = { "git", "-C", repo_root, "worktree", "add", worktree_path }
				if not branch_exists then
					command[#command + 1] = "-b"
					command[#command + 1] = branch
					command[#command + 1] = "refs/heads/" .. default_branch
				else
					command[#command + 1] = branch
				end
				run(command, function(ok, output)
					if not ok then
						vim.notify("Failed to create worktree: " .. output, vim.log.levels.ERROR)
					end
					callback(ok)
				end)
			end

			if remote_exists then
				return add(true)
			end
			run({ "git", "-C", repo_root, "rev-parse", "--verify", branch }, function(local_exists)
				add(local_exists)
			end)
		end)
	end)
end

---Callbacks waiting for the preparation under way of a project or worktree directory, besides the one that began it.
---`cloning` is the directory the preparation of a project will clone into, set before it creates the repository or
---clones.
---@type table<string, { cloning: string?, repo: string?, check_branch: boolean?, [integer]: function }>
local pending = {}

---Make `callback` wait for the preparation of `dir`, when one is under way.
---@param dir string
---@param callback function
---@return boolean joined
local function join(dir, callback)
	if not pending[dir] then
		return false
	end
	table.insert(pending[dir], callback)
	return true
end

local function repository_key(repo)
	repo = vim.trim(repo):lower():gsub("/+$", ""):gsub("%.git$", "")
	local github = repo:match("^https?://github%.com/(.+)$")
		or repo:match("^https?://www%.github%.com/(.+)$")
		or repo:match("^git@github%.com:(.+)$")
	return github or repo
end

local function join_project(dir, repo, callback)
	local attempt = pending[dir]
	if not attempt then
		return false
	end
	if repository_key(attempt.repo) ~= repository_key(repo) then
		vim.notify(
			string.format("Cannot acquire %s for %s: %s is already being acquired", repo, dir, attempt.repo),
			vim.log.levels.ERROR
		)
		callback(nil)
		return true
	end
	return join(dir, callback)
end

---Whether `dir` is being cloned into by the preparation under way of the project at `repo_dir`.
---@param repo_dir string
---@param dir string
---@return boolean
local function is_cloning(repo_dir, dir)
	return pending[repo_dir] ~= nil and pending[repo_dir].cloning == dir
end

---Begin the preparation of `dir`, and return what ends it: it forgets the preparation, then passes its result to
---`callback` and, each on its own main loop tick so that one raising leaves the others, to those that joined.
---@param dir string
---@param callback function
---@return function done
local function lead(dir, callback, repo)
	pending[dir] = { repo = repo }
	return function(result)
		local joined = pending[dir]
		pending[dir] = nil
		for _, waiter in ipairs(joined) do
			vim.schedule(function()
				waiter(result)
			end)
		end
		callback(result)
	end
end

---The first directory of `repo_dir` named after one of `config.default_branches`, if any, and that branch.
---@param repo_dir string
---@return string?
---@return string?
local function default_checkout(repo_dir)
	for _, branch in ipairs(config.default_branches) do
		local candidate = vim.fs.joinpath(repo_dir, branch)
		if vim.uv.fs_stat(candidate) then
			return candidate, branch
		end
	end
end

---Whether `repo` may be offered for creation. A name GitHub would rewrite may not, nor one ending in `.git` with a capital
---letter, which gh reports as missing even when the repository exists.
---@param repo string  Any form gh accepts
---@return boolean
local function creatable(repo)
	local name = vim.trim(repo):gsub("/+$", "")
	if name:lower():match("%.git$") and not name:match("%.git$") then
		return false
	end
	return repository_key(repo):match("[^/:]*$"):find("^[%l%d._-]+$") ~= nil
end

--- Clone `repo` from GitHub into <repo_dir>/<default branch>. When gh reports that there is no such repository and
--- `repo_dir` has no `default_checkout`, ask whether to create it as a public one, then clone it and push an initial
--- commit. Some names are never offered (see `creatable`). When it cannot be looked up and is not created,
--- notify why as an error and give `callback` nil. A creation that fails, or is refused because `repo_dir` became a
--- repository while asking, is notified as an error too.
--- @param repo string  user/repo or repo, or a URL, in a form gh accepts; a `.git` suffix is dropped from a name that is
--- not a URL
--- @param repo_dir string
--- @param callback fun(checkout: string|nil)
--- @param check? fun(branch: string)  raises to refuse a branch to clone, before anything is created; not called for one
--- already cloned
--- @param on_clone? fun(clone_dir: string)  called before cloning into a `clone_dir` that does not exist yet, and before
--- creating the repository that will be cloned there
local function obtain(repo, repo_dir, callback, check, on_clone)
	if not repo:find(":", 1, true) then
		repo = repo:gsub("%.git$", "")
	end

	local function clone(branch, created)
		local clone_dir = vim.fs.joinpath(repo_dir, branch)
		if vim.uv.fs_stat(clone_dir) then
			return callback(clone_dir)
		end
		if check then
			check(branch)
		end
		local ok, err = pcall(vim.fn.mkdir, repo_dir, "p")
		if not ok then
			vim.notify("Failed to create " .. repo_dir .. ": " .. err, vim.log.levels.ERROR)
			return callback(nil)
		end
		if on_clone then
			on_clone(clone_dir)
		end
		run({ "gh", "repo", "clone", repo, clone_dir }, function(cloned, output)
			if not cloned then
				vim.notify("Failed to clone " .. repo .. ": " .. output, vim.log.levels.ERROR)
				return callback(nil)
			end
			if not created then
				return callback(clone_dir)
			end
			run({ "git", "-C", clone_dir, "symbolic-ref", "HEAD", "refs/heads/" .. branch }, function()
				run(
					{ "git", "-C", clone_dir, "commit", "--allow-empty", "-m", "chore: initial commit" },
					function(ok, result)
						if not ok then
							vim.notify("Failed to create initial commit: " .. result, vim.log.levels.ERROR)
							return callback(nil)
						end
						run({ "git", "-C", clone_dir, "push", "-u", "origin", branch }, function(pushed, push_result)
							if not pushed then
								vim.notify("Failed to push initial commit: " .. push_result, vim.log.levels.ERROR)
								return callback(nil)
							end
							callback(clone_dir)
						end)
					end
				)
			end)
		end)
	end

	local function offer_creation(decline)
		local branch = config.default_branches[1]
		if check then
			check(branch)
		end
		require("neoplane.helpers.confirm")("Create public GitHub repository " .. repo .. "?", function(confirmed)
			if not confirmed then
				return decline()
			end
			local checkout = default_checkout(repo_dir)
			if checkout then
				return callback(checkout)
			end
			if vim.uv.fs_stat(vim.fs.joinpath(repo_dir, ".git")) then
				vim.notify(
					string.format("Cannot create %s: %s is already a repository", repo, repo_dir),
					vim.log.levels.ERROR
				)
				return callback(nil)
			end
			if check then
				check(branch)
			end
			if on_clone then
				on_clone(vim.fs.joinpath(repo_dir, branch))
			end
			run({ "gh", "repo", "create", repo, "--public" }, function(created, result)
				if not created then
					vim.notify("Failed to create repo " .. repo .. ": " .. vim.trim(result), vim.log.levels.ERROR)
					return callback(nil)
				end
				clone(branch, true)
			end)
		end)
	end

	run(
		{ "gh", "repo", "view", repo, "--json", "defaultBranchRef", "-q", ".defaultBranchRef.name" },
		function(exists, output)
			if exists and vim.trim(output) ~= "" then
				return clone(vim.trim(output), false)
			end
			if exists then
				return clone(config.default_branches[1], true)
			end
			local function fail()
				vim.notify("Failed to look up repo " .. repo .. ": " .. vim.trim(output), vim.log.levels.ERROR)
				callback(nil)
			end
			local missing = output:find("Could not resolve to a Repository", 1, true)
			if not missing or not creatable(repo) or default_checkout(repo_dir) then
				return fail()
			end
			offer_creation(fail)
		end
	)
end

--- Find the default checkout of a project, cloning its repo when missing, or creating it once confirmed when GitHub has
--- none (see `obtain`).
--- A direct repository is its own default checkout.
--- The repo comes from the `remote` frontmatter field of the project's artifact index.md.
--- A call made while the project is being cloned waits for that attempt and gets its result, unless a default checkout
--- that the attempt is not cloning exists.
--- A branch to clone that contains `/`, the default one on GitHub or else `config.default_branches[1]`, is refused before
--- anything is created or asked: the attempt ends with nil, then an assertion raises.
--- @param project string
--- @param callback fun(checkout: string|nil)
function M.ensure_project(project, callback)
	local repo_dir = vim.fs.joinpath(projects, project)
	for _, branch in ipairs(config.default_branches) do
		local candidate = vim.fs.joinpath(repo_dir, branch)
		if vim.uv.fs_stat(candidate) and not is_cloning(repo_dir, candidate) then
			return callback(candidate)
		end
	end
	if not pending[repo_dir] and paths.is_direct_repo(project) then
		return callback(repo_dir)
	end
	local repo = paths.github_repo(project)
	if pending[repo_dir] and repository_key(pending[repo_dir].repo) == repository_key(repo) then
		local clone_dir = pending[repo_dir].cloning
		if clone_dir then
			local branch = vim.fs.relpath(repo_dir, clone_dir)
			if branch:find("/", 1, true) then
				callback(nil)
				assert(false, "Cannot clone " .. repo .. ": its default branch " .. branch .. " contains /")
			end
		end
		pending[repo_dir].check_branch = true
	end
	if join_project(repo_dir, repo, callback) then
		return
	end
	local done = lead(repo_dir, callback, repo)
	obtain(repo, repo_dir, done, function(branch)
		if branch:find("/", 1, true) then
			done(nil)
			assert(false, "Cannot clone " .. repo .. ": its default branch " .. branch .. " contains /")
		end
	end, function(clone_dir)
		pending[repo_dir].cloning = clone_dir
	end)
end

--- Create a missing <projects>/<repo>/<branch> worktree before using it,
--- cloning the repo first when needed, or creating it once confirmed (see `obtain`). Other paths are left alone.
--- A call made while `dir` is being added or cloned, or while it is missing and its project is being cloned, waits for the
--- outcome.
function M.ensure_worktree(dir, callback)
	local relative = vim.fs.relpath(projects, vim.fs.abspath(dir))
	local parts = relative and vim.split(relative, "/", { plain = true, trimempty = true }) or {}
	if #parts ~= 2 then
		return callback(true)
	end
	local repo_dir = vim.fs.joinpath(projects, parts[1])
	local worktree = vim.fs.joinpath(repo_dir, parts[2])
	if join(worktree, callback) then
		return
	end
	if is_cloning(repo_dir, worktree) then
		join_project(repo_dir, paths.github_repo(parts[1]), function(checkout)
			callback(checkout ~= nil)
		end)
		return
	end
	if vim.uv.fs_stat(worktree) then
		return callback(true)
	end
	if paths.refuse_direct(parts[1]) then
		return callback(false)
	end

	M.ensure_project(parts[1], function(repo_root)
		if not repo_root then
			return callback(false)
		end
		if join(worktree, callback) then
			return
		end
		if vim.uv.fs_stat(worktree) then
			return callback(true)
		end
		add_worktree(repo_root, worktree, parts[2], vim.fs.basename(repo_root), lead(worktree, callback))
	end)
end

--- Get the best file to open in a git repository.
--- Priority: preferred relative path → README.md → first git-tracked file → README.md (fallback)
--- @param repo_dir string  Root directory of the repository
--- @param preferred_rel string|nil  Optional preferred relative path inside the repo
--- @return string  Resolved file path (may not exist yet)
local function get_default_file(repo_dir, preferred_rel)
	if preferred_rel ~= nil then
		local target = repo_dir .. "/" .. preferred_rel
		if vim.fn.filereadable(target) == 1 then
			return target
		end
	end

	local target = repo_dir .. "/README.md"
	if vim.fn.filereadable(target) == 1 then
		return target
	end

	local ls_output = vim.fn.system({ "git", "-C", repo_dir, "ls-files" })
	local first = ls_output:match("[^\n]+")
	if first then
		return repo_dir .. "/" .. first
	end

	return repo_dir .. "/README.md"
end

---`repo` without trailing slashes and `.git` suffix.
---@param repo string  Repository path, name or URL
---@return string
local function trim_repo_suffix(repo)
	return (repo:gsub("/+$", ""):gsub("%.git$", ""))
end

---The `host/owner/name` a remote URL points to, without credentials or port; nil when it has no such form, as for a
---local path.
---@param url string  URL with a scheme, or scp-like `[user@]host:owner/name`
---@return string?
local function remote_repo(url)
	local authority, path = url:match("^%a[%w+.-]*://([^/]+)/+(.+)$")
	if not authority then
		authority, path = url:match("^([^/]+):/?([^/].*)$")
	end
	if not authority then
		return nil
	end
	local host = authority:gsub("^.*@", ""):gsub(":%d*$", "")
	local owner, name = trim_repo_suffix(path):match("^([^/]+)/([^/]+)$")
	return owner and string.format("%s/%s/%s", host, owner, name)
end

---Resolve `repo` to the URL and default branch of an existing GitHub repository, following renames and completing a
---missing owner. An empty repository has no default branch. On failure, `output` is the error of gh.
---@param repo string  Any form gh accepts
---@param callback fun(ok: boolean, output: string, default_branch: string?)
local function resolve_github(repo, callback)
	local query = ".url, .defaultBranchRef.name"
	run({ "gh", "repo", "view", repo, "--json", "url,defaultBranchRef", "-q", query }, function(ok, output)
		output = vim.trim(output)
		if not ok then
			return callback(false, output)
		end
		local url, default_branch = unpack(vim.split(output, "\n", { plain = true }))
		callback(true, url, default_branch)
	end)
end

---What `git rev-parse` prints for `flag` in the repository whose `.git` is directly in `dir`; nil when there is none.
---@param dir string
---@param flag string
---@return string?
local function rev_parse(dir, flag)
	local git_dir = vim.fs.joinpath(dir, ".git")
	local command = { "git", "--git-dir", git_dir, "rev-parse", "--path-format=absolute", flag }
	local result = vim.system(command, { text = true }):wait()
	return result.code == 0 and vim.trim(result.stdout) or nil
end

---Checkout of the repository at `root`: `root` itself, unless the repository is bare. Then it is its worktree at
---<root>/<branch>, for the first branch that has one among `default_branch` and `config.default_branches`, or nil when
---none has.
---@param root string
---@param default_branch string?  Default branch on GitHub
---@return string?
local function existing_checkout(root, default_branch)
	if rev_parse(root, "--is-bare-repository") ~= "true" then
		return root
	end
	local repository = assert(rev_parse(root, "--git-common-dir"))
	for _, branch in ipairs(vim.list_extend({ default_branch }, config.default_branches)) do
		local candidate = vim.fs.joinpath(root, branch)
		if rev_parse(candidate, "--git-common-dir") == repository then
			return candidate
		end
	end
end

---Use the repository at `root` for `repo`, leaving it untouched, when its `origin` is the same GitHub repository and it
---has a checkout to open (see `existing_checkout`). Otherwise notify an error.
---@param repo string  user/repo or repo, or a URL, in a form gh accepts
---@param root string
---@param callback fun(checkout: string|nil)
local function reuse(repo, root, callback)
	local function refuse(reason)
		vim.notify(
			string.format("Cannot clone %s: %s is already a repository, and %s", repo, root, reason),
			vim.log.levels.ERROR
		)
		callback(nil)
	end

	local git_dir = vim.fs.joinpath(root, ".git")
	run({ "git", "--git-dir", git_dir, "remote", "get-url", "origin" }, function(has_origin, url)
		if not has_origin then
			return refuse("its origin remote cannot be read: " .. vim.trim(url))
		end
		local origin = remote_repo(vim.trim(url))
		if not origin then
			return refuse("its origin remote is not a GitHub URL")
		end
		resolve_github(repo, function(found, requested, default_branch)
			if not found then
				return refuse("the requested repository cannot be verified on GitHub: " .. requested)
			end
			resolve_github(origin, function(verified, existing)
				if not verified then
					return refuse(string.format("its origin %s cannot be verified on GitHub: %s", origin, existing))
				end
				if existing ~= requested then
					return refuse(string.format("its origin is %s instead of %s", existing, requested))
				end
				local checkout = existing_checkout(root, default_branch)
				if not checkout then
					return refuse("it is bare, without a worktree for a default branch")
				end
				vim.notify(
					string.format("Opening the existing checkout of %s at %s", requested, checkout),
					vim.log.levels.INFO
				)
				callback(checkout)
			end)
		end)
	end)
end

---Prompt for a GitHub repository, clone it into <projects>/<name>/<default branch> and open it. When
---<projects>/<name> is itself a repository, nothing is cloned: if its `origin` is the requested repository, it is opened
---as it is, at its default branch worktree when it is bare (see `existing_checkout`). Otherwise, or when a bare
---repository has no such worktree, an error is notified. Surrounding whitespace is trimmed from the request, an HTTP(S)
---URL of a page inside a repository on `github.com` or `www.github.com` is cut to the repository, and trailing slashes and
---a `.git` suffix are dropped. One that then names no repository, or whose only `/` were trailing ones, is refused with
---an error notification; an empty or blank one is ignored. A repository that GitHub does not have is created once
---confirmed, unless <projects>/<name> has a checkout or the name is one never offered (see `creatable`); one that cannot
---be looked up otherwise fails with an error notification (see `obtain`).
function M.clone_github()
	vim.ui.input({ prompt = "Github repo (user/repo or repo): " }, function(input)
		local request = vim.trim(input or "")
		if request == "" then
			return
		end
		local repo_url = request:match("^https?://github%.com/[^/?#]+/[^/?#]+")
			or request:match("^https?://www%.github%.com/[^/?#]+/[^/?#]+")
		local repo = trim_repo_suffix(repo_url or request)
		local name = vim.fs.basename(repo)
		if name == "" or (request:find("/") and not repo:find("/")) then
			vim.notify(string.format("Cannot clone %s: it names no repository", request), vim.log.levels.ERROR)
			return
		end

		local repo_dir = vim.fs.joinpath(projects, name)
		local function open(checkout)
			if checkout then
				require("neoplane.helpers.file_windows").show(get_default_file(checkout))
			end
		end
		if join_project(repo_dir, repo, open) then
			return
		end
		if vim.uv.fs_stat(vim.fs.joinpath(repo_dir, ".git")) then
			return reuse(repo, repo_dir, open)
		end
		local done = lead(repo_dir, open, repo)
		obtain(repo, repo_dir, done, function(branch)
			if pending[repo_dir].check_branch and branch:find("/", 1, true) then
				done(nil)
				assert(false, "Cannot clone " .. repo .. ": its default branch " .. branch .. " contains /")
			end
		end, function(clone_dir)
			pending[repo_dir].cloning = clone_dir
		end)
	end)
end

function M.create_worktree(branch, on_success)
	local toplevel = vim.trim(vim.fn.system("git rev-parse --show-toplevel"))
	if vim.v.shell_error ~= 0 then
		vim.notify("Not in a git repository", vim.log.levels.ERROR)
		return
	end
	toplevel = vim.fs.normalize(toplevel)
	if paths.refuse_direct(paths.direct_project(toplevel)) then
		return
	end

	local current_file = vim.fn.expand("%:p")
	if current_file == "" then
		vim.notify("No file open", vim.log.levels.WARN)
		return
	end
	current_file = vim.fs.normalize(current_file)

	local rel_path = current_file:sub(#toplevel + 2)

	local parent = vim.fs.dirname(toplevel)
	local worktree_path = parent .. "/" .. branch

	if vim.fn.isdirectory(worktree_path) == 1 then
		local existing_toplevel =
			vim.trim(vim.fn.system({ "git", "-C", worktree_path, "rev-parse", "--show-toplevel" }))
		if vim.v.shell_error ~= 0 or vim.fs.normalize(existing_toplevel) ~= worktree_path then
			vim.notify("Expected worktree path is occupied: " .. worktree_path, vim.log.levels.ERROR)
			return
		end

		local existing_branch = vim.trim(vim.fn.system({ "git", "-C", worktree_path, "branch", "--show-current" }))
		if vim.v.shell_error ~= 0 or existing_branch ~= branch then
			vim.notify(
				string.format("Expected %s to be on branch %s, found %s", worktree_path, branch, existing_branch),
				vim.log.levels.ERROR
			)
			return
		end

		on_success(get_default_file(worktree_path, rel_path), worktree_path)
		return
	end

	local _, default_branch = default_checkout(parent)
	if not default_branch then
		vim.notify("Default branch worktree not found in " .. parent, vim.log.levels.ERROR)
		return
	end

	add_worktree(toplevel, worktree_path, branch, default_branch, function(ok)
		if ok then
			on_success(get_default_file(worktree_path, rel_path), worktree_path)
		end
	end)
end

---Local working directories a directory command clears, from the widest scope.
local cleared_scopes = { cd = { "tcd", "lcd" }, tcd = { "lcd" }, lcd = {} }
---`haslocaldir` and `getcwd` arguments that read the current tab's or window's local directory.
local scope_args = { tcd = { -1, 0 }, lcd = {} }

---Run directory `command` to `dir` in `win`, then restore without autocommands the narrower local directories it cleared.
---@param win integer
---@param command "cd"|"tcd"|"lcd"
---@param dir string
local function change_dir(win, command, dir)
	vim.api.nvim_win_call(win, function()
		local restores = {}
		for _, scope in ipairs(cleared_scopes[command]) do
			local args = scope_args[scope]
			if vim.fn.haslocaldir(unpack(args)) == 1 then
				table.insert(restores, "noautocmd " .. scope .. " " .. vim.fn.fnameescape(vim.fn.getcwd(unpack(args))))
			end
		end
		vim.cmd[command](vim.fn.fnameescape(dir))
		for _, restore in ipairs(restores) do
			vim.cmd(restore)
		end
	end)
end

---Wipe `bufnr` so that no window can show it again. A file buffer is first closed with `config.bdelete` (see
---`helpers.delete_buffer`), which decides what its windows show next; the windows of any other buffer, such as a file
---explorer's, close with it. Raises when the buffer still has unsaved changes.
---@param bufnr integer
local function wipe_buffer(bufnr)
	if vim.bo[bufnr].buftype == "" then
		require("neoplane.helpers.delete_buffer")(bufnr)
	end
	if vim.api.nvim_buf_is_valid(bufnr) then
		vim.api.nvim_buf_delete(bufnr, {})
	end
end

local function belongs_to(bufnr, worktree_path, contains_path)
	local path = vim.api.nvim_buf_get_name(bufnr)
	if path == "" then
		return false
	end
	if contains_path then
		return contains_path(path)
	end
	return vim.startswith(vim.fs.normalize(path), worktree_path .. "/")
end

local function unsaved_buffers(worktree_path, contains_path)
	local unsaved = vim.tbl_filter(function(bufnr)
		return vim.bo[bufnr].modified and belongs_to(bufnr, worktree_path, contains_path)
	end, vim.api.nvim_list_bufs())
	return vim.tbl_map(vim.api.nvim_buf_get_name, unsaved)
end

--- Names of the buffers inside the worktree with unsaved changes, which `vacate_worktree` would have to discard.
--- A buffer counts when its `modified` option is set, which Neovim never reports for terminals, `nofile` buffers
--- and `nowrite` buffers.
--- @param worktree_path string
--- @return string[]
function M.unsaved_buffers(worktree_path)
	return unsaved_buffers(worktree_path)
end

local function move_out_and_close(worktree_path, contains_path)
	local fallback_dir = vim.fs.dirname(worktree_path)
	local function inside(dir)
		if contains_path then
			return contains_path(dir)
		end
		dir = vim.fs.normalize(dir)
		return dir == worktree_path or vim.startswith(dir, worktree_path .. "/")
	end
	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		local tabnr = vim.api.nvim_tabpage_get_number(tab)
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
			if vim.fn.haslocaldir(win, tabnr) == 1 and inside(vim.fn.getcwd(win, tabnr)) then
				change_dir(win, "lcd", fallback_dir)
			end
		end
		if vim.fn.haslocaldir(-1, tabnr) == 1 and inside(vim.fn.getcwd(-1, tabnr)) then
			change_dir(vim.api.nvim_tabpage_get_win(tab), "tcd", fallback_dir)
		end
	end
	if inside(vim.fn.getcwd(-1, -1)) then
		change_dir(vim.api.nvim_get_current_win(), "cd", fallback_dir)
	end
	if contains_path and #unsaved_buffers(worktree_path, contains_path) ~= 0 then
		return false
	end
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if
			(not contains_path or vim.api.nvim_buf_is_valid(bufnr)) and belongs_to(bufnr, worktree_path, contains_path)
		then
			if contains_path then
				if vim.bo[bufnr].modified then
					return false
				end
				-- Even a non-forced wipe can discard edits made by an autocmd during that wipe.
				vim.cmd.bwipeout({ args = { tostring(bufnr) }, mods = { noautocmd = true } })
			else
				wipe_buffer(bufnr)
			end
		end
	end
	return true
end

---True while `vacate_worktree` moves directories and closes buffers, so the task panel ignores the resulting
---`DirChanged` events.
M.vacating = false

local function vacate_worktree(worktree_path, merging, contains_path)
	require("neoplane.terms").kill_in_dir(worktree_path, merging, contains_path)
	M.vacating = true
	local ok, vacated = pcall(move_out_and_close, worktree_path, contains_path)
	M.vacating = false
	if not ok then
		error(vacated, 0)
	end
	return vacated
end

--- Prepare a worktree for removal by another process: kill its non-artifact terminals, move the window, tab and
--- global working directories set inside it to its parent directory, and wipe its buffers. A file buffer is first
--- closed with `config.bdelete`, which decides what its windows show next, or force-deleted when it is not set; the
--- windows of any other buffer, such as a file explorer's, close with it. Raises, leaving that buffer and the next
--- ones, when a buffer keeps unsaved changes.
--- Leaves every other directory, window and buffer as it was.
--- @param worktree_path string
--- @param merging boolean|nil  Vacated by the merge queue, whose kills dismiss no auto mode task
function M.vacate_worktree(worktree_path, merging)
	vacate_worktree(worktree_path, merging)
end

local function replace_unmodifiable_buffer()
	if vim.api.nvim_buf_get_name(0) == "" and not vim.bo.modifiable and not vim.wo.winfixbuf then
		vim.cmd.enew()
	end
end

local function remove_vacated_worktree(worktree_path, on_success, command)
	run(command, function(removed, result)
		if not removed then
			vim.notify("Failed to remove worktree: " .. result, vim.log.levels.ERROR)
			return
		end
		if on_success then
			on_success(worktree_path)
		end
	end)
end

--- Remove a worktree after vacating it (see `vacate_worktree`). When the current buffer is then unnamed and
--- not modifiable, it is replaced with an empty buffer, unless its window has `winfixbuf`, such as a panel.
--- @param worktree_path string
--- @param on_success fun(worktree_path: string)|nil
--- @param force boolean|nil  Remove even with tracked changes or untracked files
function M.remove_worktree(worktree_path, on_success, force)
	local command = { "git", "-C", worktree_path, "worktree", "remove" }
	if force then
		table.insert(command, "--force")
	end
	table.insert(command, worktree_path)
	M.vacate_worktree(worktree_path)
	replace_unmodifiable_buffer()
	remove_vacated_worktree(worktree_path, on_success, command)
end

local function removal_output(cwd, ...)
	local started, process = pcall(vim.system, { "git", "-C", cwd, ... })
	if started then
		local result = process:wait()
		if result.code == 0 then
			return result.stdout
		end
	end
end

local function removal_worktree(path)
	if path == "" then
		return nil
	end
	path = vim.fs.abspath(path)
	local stat = vim.uv.fs_stat(path)
	if not stat then
		return nil
	end
	local directory = stat.type == "directory"
	local artifact = path
	if not vim.fs.relpath(dirs.artifacts, path) then
		local root, real_path = vim.uv.fs_realpath(dirs.artifacts), vim.uv.fs_realpath(path)
		local relative = root and real_path and vim.fs.relpath(root, real_path)
		artifact = relative and vim.fs.joinpath(dirs.artifacts, relative)
	end
	if artifact then
		local project = not directory and paths.artifact_project(vim.fs.dirname(artifact))
		if not project then
			return nil
		end
		local checkouts = paths.checkouts(artifact)
		if #checkouts == 1 and checkouts[1] ~= paths.default_checkout(project) then
			return vim.uv.fs_realpath(checkouts[1])
		end
		return nil
	end
	local root = removal_output(directory and path or vim.fs.dirname(path), "rev-parse", "--show-toplevel")
	return root and vim.uv.fs_realpath(root:sub(1, -2)) or nil
end

local function worktree_contains(worktree_path, path)
	if path:match("^%a[%w+.-]*://") then
		return false
	end
	local function inside(name)
		return name ~= nil and (name == worktree_path or vim.startswith(name, worktree_path .. "/"))
	end
	if inside(vim.fs.normalize(path, { expand_env = false })) or inside(vim.uv.fs_realpath(path)) then
		return true
	end
	-- New buffers may not exist on disk yet; their first existing parent can still resolve into the worktree.
	for parent in vim.fs.parents(path) do
		local real = vim.uv.fs_realpath(parent)
		if real then
			return inside(real)
		end
	end
	return false
end

local function removable_checkout(worktree_path)
	local output = removal_output(worktree_path, "worktree", "list", "--porcelain", "-z")
	if output == nil then
		return false
	end
	-- Git lists the main worktree first, even when it is bare.
	for index, record in ipairs(vim.split(output, "\0\0", { plain = true })) do
		local fields = vim.split(record, "\0", { plain = true })
		if index > 1 and fields[1] == "worktree " .. worktree_path then
			for _, field in ipairs(fields) do
				local branch = field:match("^branch refs/heads/(.+)$")
				if
					vim.startswith(field, "locked") or (branch and vim.tbl_contains(config.default_branches, branch))
				then
					return false
				end
			end
			return true
		end
	end
	return false
end

local function idle_checkout(worktree_path)
	if paths.in_rebase(worktree_path) then
		return false
	end
	local git_dir = removal_output(worktree_path, "rev-parse", "--absolute-git-dir")
	if not git_dir then
		return false
	end
	git_dir = git_dir:sub(1, -2)
	-- A cherry-pick or revert sequence can still be pending after one step is committed by hand.
	for _, marker in ipairs({
		"MERGE_HEAD",
		"CHERRY_PICK_HEAD",
		"REVERT_HEAD",
		"BISECT_START",
		"sequencer",
		"rebase-apply",
	}) do
		local _, _, errname = vim.uv.fs_lstat(vim.fs.joinpath(git_dir, marker))
		if errname ~= "ENOENT" then
			return false
		end
	end
	return true
end

local function verifiable_index(worktree_path)
	local output = removal_output(worktree_path, "ls-files", "-v", "--stage", "-z")
	if output == nil then
		return false
	end
	for _, entry in ipairs(vim.split(output, "\0", { plain = true, trimempty = true })) do
		-- Lowercase means assume-unchanged; S means skip-worktree. Status can miss edits in either case.
		if entry:match("^[a-zS] ") then
			return false
		end
		local submodule = entry:match("^. 160000 [^\t]+\t(.+)$")
		if submodule and vim.uv.fs_lstat(vim.fs.joinpath(worktree_path, submodule, ".git")) then
			-- Git refuses a populated submodule even when the checkout is clean.
			return false
		end
	end
	return true
end

local function eligible_for_removal(worktree_path, contains_path)
	if not removable_checkout(worktree_path) or not idle_checkout(worktree_path) then
		return false
	end
	local default = M.default_branch_ref(worktree_path)
	if not default then
		return false
	end
	local ancestor = removal_output(worktree_path, "merge-base", "--is-ancestor", "HEAD", "refs/heads/" .. default)
	if ancestor == nil or not verifiable_index(worktree_path) then
		return false
	end
	local status = removal_output(
		worktree_path,
		"-c",
		"core.fsmonitor=false",
		"status",
		"--porcelain",
		"--untracked-files=all",
		"--ignore-submodules=none"
	)
	return status == "" and #unsaved_buffers(worktree_path, contains_path) == 0
end

local function checkout_is_vacated(worktree_path, contains_path)
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		if belongs_to(bufnr, worktree_path, contains_path) then
			return false
		end
	end
	if contains_path(vim.fn.getcwd(-1, -1)) then
		return false
	end
	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		local tabnr = vim.api.nvim_tabpage_get_number(tab)
		if contains_path(vim.fn.getcwd(-1, tabnr)) then
			return false
		end
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
			if contains_path(vim.fn.getcwd(win, tabnr)) then
				return false
			end
		end
	end
	return #require("neoplane.terms").panel_history.filter(function(item)
		return not item.artifact
			and item.status ~= "preparing"
			and contains_path(item.cwd)
			and not (item.term.has_accepted_shutdown and item.term:has_accepted_shutdown())
	end) == 0
end

---Remove the linked checkout for an artifact with one non-default checkout, or for a file or directory inside it.
---Check eligibility before vacating and again before removal, without asking. The checkout must be unlocked, have no
---pending merge, rebase, cherry-pick, revert, bisect or `git am`, have no unsaved or uncommitted changes except
---ignored files, and have its HEAD in the default branch. An index that can hide edits, or a populated submodule, prevents
---removal. Symlink spellings count when checking and vacating. Keep the checkout if buffers, working directories, or
---non-artifact terminals that are not shutting down remain after vacating.
---@param path string
---@param on_success? fun(worktree_path: string)
function M.remove_clean_worktree(path, on_success)
	local worktree_path = removal_worktree(path)
	if not worktree_path then
		return
	end
	local function contains_path(candidate)
		return worktree_contains(worktree_path, candidate)
	end
	if
		not eligible_for_removal(worktree_path, contains_path) or not vacate_worktree(worktree_path, nil, contains_path)
	then
		return
	end
	replace_unmodifiable_buffer()
	if
		not eligible_for_removal(worktree_path, contains_path) or not checkout_is_vacated(worktree_path, contains_path)
	then
		return
	end
	-- Git's final check must also see untracked files even when the user's status configuration hides them.
	remove_vacated_worktree(worktree_path, on_success, {
		"git",
		"-C",
		worktree_path,
		"-c",
		"status.showUntrackedFiles=all",
		"-c",
		"core.fsmonitor=false",
		"worktree",
		"remove",
		"--",
		worktree_path,
	})
end

--- Remove the worktree containing the current buffer, confirming only when it has unique commits.
--- Cancellation files and worktrees without unique commits skip confirmation, including for dirty worktrees.
function M.remove_current_worktree(on_success, skip_confirmation)
	local current_file = vim.fn.expand("%:p")
	if current_file == "" then
		vim.notify("No file open", vim.log.levels.WARN)
		return
	end

	run({ "git", "-C", vim.fs.dirname(current_file), "rev-parse", "--show-toplevel" }, function(ok, output)
		if not ok then
			vim.notify("Current file is not in a git worktree", vim.log.levels.ERROR)
			return
		end
		local worktree_path = vim.fs.normalize(vim.trim(output))
		run({ "git", "-C", worktree_path, "status", "--porcelain" }, function(status_ok, status)
			assert(status_ok, status)
			local dirty = vim.trim(status) ~= ""
			if vim.fs.basename(current_file) == "cancellation.md" or (skip_confirmation and not dirty) then
				M.remove_worktree(worktree_path, on_success, dirty)
				return
			end
			do
				local default = M.default_branch_ref(worktree_path)
				if default then
					local commits = vim.fn.system({
						"git",
						"-C",
						worktree_path,
						"rev-list",
						"--count",
						"refs/heads/" .. default .. "..HEAD",
					})
					if vim.v.shell_error == 0 and vim.trim(commits) == "0" then
						M.remove_worktree(worktree_path, on_success, dirty)
						return
					end
				end
			end
			local prompt = dirty
					and ("Worktree " .. worktree_path .. " has uncommitted or untracked files. Force remove?")
				or ("Remove worktree " .. worktree_path .. "?")
			require("neoplane.helpers.confirm")(prompt, function(confirmed)
				if confirmed then
					M.remove_worktree(worktree_path, on_success, dirty)
				end
			end)
		end)
	end)
end

function M.merge_to_default()
	local current_file = vim.fn.expand("%:p")
	if current_file == "" then
		vim.notify("No file open", vim.log.levels.WARN)
		return
	end

	run({ "git", "-C", vim.fs.dirname(current_file), "rev-parse", "--show-toplevel" }, function(ok, output)
		if not ok then
			vim.notify("Current file is not in a git worktree", vim.log.levels.ERROR)
			return
		end
		local worktree_path = vim.fs.normalize(vim.trim(output))
		local branch = vim.trim(vim.fn.system({ "git", "-C", worktree_path, "branch", "--show-current" }))
		if vim.v.shell_error ~= 0 or branch == "" or vim.tbl_contains(config.default_branches, branch) then
			vim.notify("Current worktree must be on a non-default branch", vim.log.levels.ERROR)
			return
		end
		local default_path = default_checkout(vim.fs.dirname(worktree_path))
		if not default_path then
			vim.notify("Default branch worktree not found", vim.log.levels.ERROR)
			return
		end
		local target = vim.fs.basename(default_path)
		local message = "Merge " .. branch
		local source = paths.link_values(opened_checkout(current_file, worktree_path), branch)[1]
		if source and not paths.source(source).default then
			message = paths.commit_message(source)
		end
		require("neoplane.helpers.confirm")("Merge " .. branch .. " into " .. target .. "?", function(confirmed)
			if not confirmed then
				return
			end
			local function check_clean(path, callback)
				run({ "git", "-C", path, "status", "--porcelain" }, function(clean, status)
					if not clean or status ~= "" then
						vim.notify("Worktree must be clean before merging: " .. path, vim.log.levels.ERROR)
						return
					end
					callback()
				end)
			end
			check_clean(worktree_path, function()
				check_clean(default_path, function()
					run({ "git", "-C", worktree_path, "rebase", target }, function(rebased, result)
						if not rebased then
							vim.notify(
								"Rebase failed; resolve conflicts before merging: " .. result,
								vim.log.levels.ERROR
							)
							return
						end
						run(
							{ "git", "-C", worktree_path, "rev-list", "--count", target .. "..HEAD" },
							function(counted, count_output)
								if not counted then
									vim.notify("Failed to count branch commits: " .. count_output, vim.log.levels.ERROR)
									return
								end
								local count = tonumber(vim.trim(count_output))
								assert(count)
								local function fast_forward()
									run(
										{ "git", "-C", default_path, "merge", "--ff-only", branch },
										function(merged, merge_result)
											if not merged then
												vim.notify(
													"Failed to fast-forward default branch: " .. merge_result,
													vim.log.levels.ERROR
												)
												return
											end
											M.remove_current_worktree(function()
												require("neoplane.helpers.ensure_dir").ensure_dir(default_path)
											end, true)
										end
									)
								end
								if count <= 1 then
									fast_forward()
									return
								end
								run({ "git", "-C", worktree_path, "rev-parse", "HEAD" }, function(saved, original_head)
									if not saved then
										vim.notify("Failed to save branch tip: " .. original_head, vim.log.levels.ERROR)
										return
									end
									local original = vim.trim(original_head)
									run(
										{ "git", "-C", worktree_path, "reset", "--soft", target },
										function(reset, reset_result)
											if not reset then
												vim.notify(
													"Failed to prepare squash: " .. reset_result,
													vim.log.levels.ERROR
												)
												return
											end
											run(
												{ "git", "-C", worktree_path, "commit", "-m", message },
												function(committed, commit_result)
													if not committed then
														run(
															{ "git", "-C", worktree_path, "reset", "--hard", original },
															function(restored, restore_result)
																vim.notify(
																	"Failed to commit squash: "
																		.. commit_result
																		.. (
																			restored and ""
																			or "; restoration failed: "
																				.. restore_result
																		),
																	vim.log.levels.ERROR
																)
															end
														)
														return
													end
													fast_forward()
												end
											)
										end
									)
								end)
							end
						)
					end)
				end)
			end)
		end)
	end)
end

---First of `default_branches` with a local ref in the repository of `cwd`, or nil when none has one.
---@param cwd string
---@return string|nil
function M.default_branch_ref(cwd)
	for _, branch in ipairs(config.default_branches) do
		local _, code =
			discovery.system({ "git", "-C", cwd, "show-ref", "--verify", "--quiet", "refs/heads/" .. branch })
		if code == 0 then
			return branch
		end
	end
end

---The worktree of the repository of `cwd` that has `branch` checked out, if any, and the detached ones.
---@param cwd string
---@param branch string
---@return string? path
---@return string[] detached
local function checked_out(cwd, branch)
	local output, code = discovery.systemlist({ "git", "-C", cwd, "worktree", "list", "--porcelain" })
	assert(code == 0, "Cannot list worktrees of " .. cwd)
	local path, worktree
	local detached = {}
	for _, line in ipairs(output) do
		worktree = line:match("^worktree (.+)$") or worktree
		if line == "branch refs/heads/" .. branch then
			path = path or worktree
		elseif line == "detached" then
			table.insert(detached, worktree)
		end
	end
	return path, detached
end

local function unnamed_apply_rebase(cwd)
	local subject, code = discovery.system({
		"git",
		"-C",
		cwd,
		"reflog",
		"show",
		"-1",
		"--no-show-signature",
		"--format=%gs",
		"HEAD",
		"--",
	})
	local starting = code == 0 and vim.startswith(subject, "rebase (start): checkout ")
	return paths.in_apply_rebase(cwd) or starting
end

---Worktree of the repository of `cwd` that has `branch` checked out or is rebasing it. Failing that, one with signs
---of an apply-backend rebase whose branch Git has yet to record. Nil when there is neither.
---@param cwd string
---@param branch string
---@return string? path
---@return boolean? rebasing whether `path` showed signs of a rebase when found
function M.worktree(cwd, branch)
	local path, detached = checked_out(cwd, branch)
	if path then
		return path
	end
	local unnamed
	for _, worktree in ipairs(detached) do
		local head = paths.rebase_head(worktree)
		if head == "refs/heads/" .. branch then
			return worktree, true
		elseif not head and unnamed_apply_rebase(worktree) then
			unnamed = worktree
		end
	end
	if unnamed then
		return unnamed, true
	end
	if #detached > 0 then
		return (checked_out(cwd, branch))
	end
end

---Commit hash checked out in the worktree at `path`.
---@param path string
---@return string
function M.head(path)
	local output, code = discovery.system({ "git", "-C", path, "rev-parse", "HEAD" })
	assert(code == 0, "Cannot read HEAD of " .. path)
	return vim.trim(output)
end

---Whether the worktree at `path` has uncommitted changes, untracked files included.
---@param path string
---@return boolean
function M.dirty(path)
	local output, code = discovery.system({ "git", "-C", path, "status", "--porcelain" })
	assert(code == 0, "Cannot read the status of " .. path)
	return output ~= ""
end

---Prompt for a branch name, create its worktree and call `cb` with the file to open there and the worktree path. When
---the current window has `winfixbuf` by then, such as a panel, focus first moves to the last file window, or to a new
---split when there is none, so `cb` can run `:edit`.
---@param cb fun(file: string, worktree_path: string)
function M.create_worktree_from_input(cb)
	vim.ui.input({ prompt = "Branch name: " }, function(branch)
		if not branch or branch == "" then
			return
		end
		M.create_worktree(branch, function(file, worktree_path)
			require("neoplane.helpers.file_windows").focus_replaceable_window()
			cb(file, worktree_path)
		end)
	end)
end

return M
