local M = {}

local log_path

local function log(...)
	local file = assert(io.open(log_path, "a"))
	file:write(os.date("%H:%M:%S "), string.format("%.3f ", vim.uv.hrtime() / 1e9), table.concat(vim.tbl_map(tostring, { ... }), " "), "\n")
	file:close()
end
M.log = log

local function gitsigns_cache()
	local ok, cache = pcall(require, "gitsigns.cache")
	return ok and cache.cache or nil
end

local function toplevel(entry)
	return entry and entry.git_obj and entry.git_obj.repo and entry.git_obj.repo.toplevel
end

function M.snapshot(label)
	local cache = gitsigns_cache() or {}
	log("== snapshot", label, "cwd", vim.fn.getcwd(), "cur", vim.api.nvim_get_current_buf())
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		log(
			"  buf",
			bufnr,
			vim.api.nvim_buf_get_name(bufnr),
			"loaded",
			vim.api.nvim_buf_is_loaded(bufnr),
			"listed",
			vim.bo[bufnr].buflisted,
			"gitsigns",
			toplevel(cache[bufnr]) or "-"
		)
	end
	for _, win in ipairs(vim.api.nvim_list_wins()) do
		log("  win", win, "buf", vim.api.nvim_win_get_buf(win), "cwd", vim.fn.getcwd(win))
	end
end

function M.start(worktree_path)
	local function inside(path)
		return path ~= nil and (path == worktree_path or vim.startswith(path, worktree_path .. "/"))
	end
	local paths = require("neoplane.terms.artifacts.paths")
	local dir = vim.fs.joinpath(paths.project_artifacts(paths.project(worktree_path)), "fix worktree gitsigns errors")
	assert(vim.fn.mkdir(dir, "p") == 1, "Failed to create worktree debug directory")
	log_path = vim.fs.joinpath(dir, "worktree-debug.log")
	log("######## remove_worktree", worktree_path)
	M.snapshot("before")
	local cache = gitsigns_cache()
	if cache and not getmetatable(cache) then
		setmetatable(cache, {
			__newindex = function(t, bufnr, entry)
				rawset(t, bufnr, entry)
				if inside(toplevel(entry)) then
					log(
						"!! gitsigns attached",
						bufnr,
						vim.api.nvim_buf_get_name(bufnr),
						"to",
						toplevel(entry),
						"\n" .. debug.traceback()
					)
				end
			end,
		})
	end
	local reported = {}
	local group = vim.api.nvim_create_augroup("neoplane.debug_worktree", { clear = true })
	vim.api.nvim_create_autocmd({ "BufEnter", "CursorMoved", "BufReadPost", "BufAdd" }, {
		group = group,
		callback = function(args)
			local entry = (gitsigns_cache() or {})[args.buf]
			if inside(toplevel(entry)) and not reported[args.buf] then
				reported[args.buf] = true
				log("!! stale gitsigns entry on", args.event, args.buf, vim.api.nvim_buf_get_name(args.buf))
				M.snapshot("stale")
				vim.notify("neoplane: stale gitsigns entry, see " .. log_path, vim.log.levels.WARN)
			end
		end,
	})
	vim.defer_fn(function()
		M.snapshot("after 30s")
		vim.api.nvim_del_augroup_by_id(group)
	end, 30000)
end

return M
