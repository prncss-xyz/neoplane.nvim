local M = {}

local log_path

local function log(...)
	if not log_path then
		local paths = require("neoplane.terms.artifacts.paths")
		local dir = vim.fs.joinpath(paths.project_artifacts("neoplane.nvim"), "fix worktree gitsigns errors")
		vim.fn.mkdir(dir, "p")
		log_path = vim.fs.joinpath(dir, "worktree-debug.log")
	end
	local file = assert(io.open(log_path, "a"))
	file:write(
		os.date("%m-%d %H:%M:%S "),
		string.format("%.3f ", vim.uv.hrtime() / 1e9),
		table.concat(vim.tbl_map(tostring, { ... }), " "),
		"\n"
	)
	file:close()
end
M.log = log

local function gitsigns_cache()
	local cache_mod = package.loaded["gitsigns.cache"]
	return cache_mod and cache_mod.cache or {}
end

local function repo_of(entry)
	return entry and entry.git_obj and entry.git_obj.repo
end

local function exists(path)
	return path ~= nil and vim.uv.fs_stat(path) ~= nil
end

local function safe(fn)
	return function(...)
		local ok, err = xpcall(fn, debug.traceback, ...)
		if not ok then
			pcall(log, "!! instrumentation error", err)
		end
	end
end

function M.snapshot(label)
	log("== snapshot", label, "cwd", vim.fn.getcwd(), "cur", vim.api.nvim_get_current_buf())
	local cache = gitsigns_cache()
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local repo = repo_of(cache[bufnr])
		if repo or vim.api.nvim_buf_is_loaded(bufnr) then
			log(
				"  buf",
				bufnr,
				vim.api.nvim_buf_get_name(bufnr),
				"loaded",
				vim.api.nvim_buf_is_loaded(bufnr),
				"listed",
				vim.bo[bufnr].buflisted,
				"gitsigns",
				repo and (repo.toplevel .. " gitdir " .. repo.gitdir .. " exists " .. tostring(exists(repo.toplevel)))
					or "-"
			)
		end
	end
	for _, tab in ipairs(vim.api.nvim_list_tabpages()) do
		for _, win in ipairs(vim.api.nvim_tabpage_list_wins(tab)) do
			log(
				"  tab",
				tab,
				"win",
				win,
				"buf",
				vim.api.nvim_win_get_buf(win),
				"cwd",
				vim.fn.getcwd(win, vim.api.nvim_tabpage_get_number(tab))
			)
		end
	end
end

local reported = {}

local function report_missing(repo, where)
	local key = repo.gitdir .. "\0" .. repo.toplevel
	if reported[key] then
		return
	end
	reported[key] = true
	log("!! missing toplevel in", where, "toplevel", repo.toplevel, "gitdir", repo.gitdir, "refs", repo._refs)
	log("  created", repo._debug_created or "before instrumentation")
	for bufnr, entry in pairs(gitsigns_cache()) do
		if repo_of(entry) == repo then
			log("  used by buf", bufnr, vim.api.nvim_buf_get_name(bufnr), "file", entry.file)
		end
	end
	log("  traceback\n" .. debug.traceback())
	vim.schedule(function()
		M.snapshot("missing toplevel")
		vim.notify("neoplane: gitsigns repo with missing toplevel, see " .. log_path, vim.log.levels.WARN)
	end)
end

local installed = false

function M.install()
	if installed then
		return
	end
	local ok, Repo = pcall(require, "gitsigns.git.repo")
	if not ok then
		return
	end
	installed = true
	log("######## instrumentation installed pid", vim.fn.getpid())

	local new = Repo._new
	Repo._new = function(info)
		local created = string.format("toplevel %s gitdir %s\n%s", info.toplevel, info.gitdir, debug.traceback())
		safe(log)("repo new", created)
		local repo = new(info)
		repo._debug_created = created
		return repo
	end

	local close = Repo._close
	Repo._close = function(self)
		safe(log)("repo close toplevel", self.toplevel, "gitdir", self.gitdir)
		return close(self)
	end

	local command = Repo.command
	Repo.command = function(self, args, spec)
		if not exists(self.toplevel) then
			safe(report_missing)(self, "command " .. table.concat(args, " "))
		end
		return command(self, args, spec)
	end

	local cache = require("gitsigns.cache").cache
	setmetatable(cache, {
		__newindex = function(t, bufnr, entry)
			rawset(t, bufnr, entry)
			safe(function()
				local repo = repo_of(entry)
				local name = vim.api.nvim_buf_get_name(bufnr)
				local foreign = repo and name ~= "" and not vim.startswith(vim.fs.normalize(name), repo.toplevel .. "/")
				log(
					foreign and "!! attach outside toplevel" or "attach",
					bufnr,
					name,
					"file",
					entry.file,
					"toplevel",
					repo and repo.toplevel,
					"gitdir",
					repo and repo.gitdir
				)
				if foreign then
					log("  traceback\n" .. debug.traceback())
				end
			end)()
		end,
	})
end

function M.start(worktree_path)
	M.install()
	log("######## remove_worktree", worktree_path)
	M.snapshot("before")
end

return M
