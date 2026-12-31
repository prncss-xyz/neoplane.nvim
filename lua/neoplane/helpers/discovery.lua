local M = {}
local readers = {}

function M.is_async()
	return readers[coroutine.running()] == true
end

---Run discovery as a main-loop coroutine that yields for filesystem and Git I/O.
---A superseded coroutine does not resume.
function M.run(read, current, complete)
	local thread = coroutine.create(read)
	local function finish(ok, result)
		readers[thread] = nil
		complete(ok, result)
	end
	local function resume(...)
		if not current() then
			return finish(nil)
		end
		local ok, request = coroutine.resume(thread, ...)
		if not ok or coroutine.status(thread) == "dead" then
			return finish(ok, request)
		end
		local started, problem = pcall(request, resume)
		if not started then
			finish(false, problem)
		end
	end
	readers[thread] = true
	resume()
end

---Run a callback outside discovery. Its effects may publish a new snapshot before this reader resumes.
function M.on_main(callback, ...)
	if not M.is_async() then
		return callback(...)
	end
	local args = table.pack(...)
	local result = coroutine.yield(function(resume)
		local values = table.pack(pcall(callback, unpack(args, 1, args.n)))
		vim.schedule(function()
			resume(values)
		end)
	end)
	if not result[1] then
		error(result[2], 0)
	end
	return unpack(result, 2, result.n)
end

local function fs(operation, ...)
	if not M.is_async() then
		return vim.uv[operation](...)
	end
	local args = { ... }
	return coroutine.yield(function(resume)
		table.insert(
			args,
			vim.schedule_wrap(function(_, result)
				resume(result)
			end)
		)
		vim.uv[operation](unpack(args))
	end)
end

---Run a pure filesystem walk on a libuv worker during discovery, otherwise run it directly.
---The worker function must not capture locals or access editor state.
function M.walk(scan, ...)
	if not M.is_async() then
		return scan(...)
	end
	local args = table.pack(...)
	return coroutine.yield(function(resume)
		local work = vim.uv.new_work(scan, vim.schedule_wrap(resume))
		assert(work:queue(unpack(args, 1, args.n)))
	end)
end

function M.stat(path)
	return fs("fs_stat", path)
end

function M.lstat(path)
	return fs("fs_lstat", path)
end

function M.realpath(path)
	return fs("fs_realpath", path)
end

function M.scandir(path)
	return fs("fs_scandir", path)
end

function M.dir(path)
	if not M.is_async() then
		return vim.fs.dir(path)
	end
	local handle = M.scandir(path)
	return function()
		if handle then
			return vim.uv.fs_scandir_next(handle)
		end
	end
end

function M.readable(path)
	if not M.is_async() then
		return vim.fn.filereadable(path) == 1
	end
	local stat = M.stat(path)
	return stat ~= nil and stat.type ~= "directory" and fs("fs_access", path, "R") == true
end

---Read a file (or a bounded prefix) and deliver its contents and whether it opened on the main loop.
function M.read_file(path, callback, bytes)
	local done = vim.schedule_wrap(callback)
	-- Keep the descriptor in the request: the reader may be superseded before it resumes.
	vim.uv.fs_open(path, "r", 438, function(_, fd)
		if not fd then
			return done(nil, false)
		end
		local function close(data)
			vim.uv.fs_close(fd, function()
				done(data, true)
			end)
		end
		local function read(size)
			vim.uv.fs_read(fd, size, 0, function(err, data)
				close(not err and data or nil)
			end)
		end
		if bytes then
			return read(bytes)
		end
		vim.uv.fs_fstat(fd, function(_, stat)
			if not stat then
				return close(nil)
			end
			read(stat.size)
		end)
	end)
end

function M.read(path, bytes)
	if not M.is_async() then
		local file = io.open(path, "r")
		if not file then
			return nil, false
		end
		local data = file:read(bytes or "*a")
		file:close()
		return data, true
	end
	return coroutine.yield(function(resume)
		M.read_file(path, resume, bytes)
	end)
end

---Run `command` like `vim.system(command, opts):wait()`, yielding during discovery, where a command that cannot start
---gives the code -1 and its error as `stderr` instead of raising.
---@param command string[]
---@param opts vim.SystemOpts
---@return { code: integer, signal: integer, stdout?: string, stderr?: string }
function M.process(command, opts)
	if not M.is_async() then
		return vim.system(command, opts):wait()
	end
	return coroutine.yield(function(resume)
		local ok, problem = pcall(vim.system, command, opts, vim.schedule_wrap(resume))
		if not ok then
			vim.schedule(function()
				resume({ code = -1, signal = 0, stderr = problem })
			end)
		end
	end)
end

function M.system(command)
	if not M.is_async() then
		local output = vim.fn.system(command)
		return output, vim.v.shell_error
	end
	local result = M.process(command, { text = true })
	-- system() substitutes SOH for NUL in its string result (Git config records use NUL).
	return (result.stdout or ""):gsub("%z", "\1"), result.code
end

function M.systemlist(command)
	if not M.is_async() then
		local output = vim.fn.systemlist(command)
		return output, vim.v.shell_error
	end
	local output, code = M.system(command)
	return output == "" and {} or vim.split(output:gsub("\n$", ""), "\n", { plain = true }), code
end

return M
