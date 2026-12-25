local M = {}

local host = require("neoplane.terms.host")

local filetype = "neoplane-terminal"

---@class neoplane.TerminalOpts
---@field cmd? string command run through 'shell'; defaults to 'shell' itself
---@field env? table<string, string>
---@field dir? string working directory; defaults to the current directory
---@field auto_scroll? boolean scroll to the bottom on output while in normal mode; defaults to true
---@field close_on_exit? fun(exit_code: integer): boolean whether to close the window and delete the buffer when the job exits
---@field on_open? fun(terminal: neoplane.Terminal)
---@field on_create? fun(terminal: neoplane.Terminal)
---@field on_exit? fun(terminal: neoplane.Terminal, job_id: integer, exit_code: integer)
---@field on_start_failure? fun(reason: string) reports a job that cannot start; a fresh buffer is deleted so the next open retries, while a reused buffer is retained; without it, starting raises instead; a background start deletes a fresh buffer and retains a reused buffer

---@class neoplane.Terminal: neoplane.TerminalOpts
---@field dir string
---@field auto_scroll boolean
---@field bufnr? integer
---@field job_id? integer
---@field window? integer set only while the buffer is displayed in the host window
local Terminal = {}
Terminal.__index = host.index(Terminal)

---@type table<integer, neoplane.Terminal>
local by_bufnr = {}

---@param opts neoplane.TerminalOpts
---@return neoplane.Terminal
function M.new(opts)
	return setmetatable({
		cmd = opts.cmd,
		env = opts.env,
		dir = opts.dir or vim.uv.cwd(),
		auto_scroll = opts.auto_scroll ~= false,
		close_on_exit = opts.close_on_exit,
		on_open = opts.on_open,
		on_create = opts.on_create,
		on_exit = opts.on_exit,
		on_start_failure = opts.on_start_failure,
	}, Terminal)
end

---@param bufnr integer
---@return neoplane.Terminal?
function M.find(bufnr)
	return by_bufnr[bufnr]
end

local function has_buffer(terminal)
	return terminal.bufnr ~= nil and vim.api.nvim_buf_is_valid(terminal.bufnr)
end

Terminal.has_buffer = has_buffer

local function create_buffer(terminal)
	local bufnr = vim.api.nvim_create_buf(false, false)
	terminal.bufnr = bufnr
	by_bufnr[bufnr] = terminal
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = bufnr,
		once = true,
		callback = function()
			by_bufnr[bufnr] = nil
		end,
	})
end

function Terminal:is_open()
	return self.window ~= nil
end

local function scroll_bottom(terminal)
	if not terminal:is_open() then
		return
	end
	vim.api.nvim_win_call(terminal.window, function()
		local mode = vim.api.nvim_get_mode().mode
		if mode == "n" or mode == "nt" then
			vim.cmd("normal! G")
		end
	end)
end

local function handle_exit(terminal, bufnr, job_id, exit_code)
	if terminal.on_exit then
		terminal.on_exit(terminal, job_id, exit_code)
	end
	if terminal.bufnr == bufnr and terminal.close_on_exit and terminal.close_on_exit(exit_code) then
		terminal:close()
		if vim.api.nvim_buf_is_loaded(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
	end
end

---@return boolean started false when the job could not start and `on_start_failure` is set
---@return string? reason why the job could not start
local function start(terminal, cleanup_on_failure)
	local bufnr = terminal.bufnr
	local function jobstart()
		return vim.api.nvim_buf_call(bufnr, function()
			return vim.fn.jobstart(terminal.cmd or vim.o.shell, {
				term = true,
				cwd = terminal.dir,
				env = terminal.env,
				on_exit = function(job_id, exit_code)
					handle_exit(terminal, bufnr, job_id, exit_code)
				end,
				on_stdout = terminal.auto_scroll and function()
					scroll_bottom(terminal)
				end or nil,
			})
		end)
	end
	if terminal.on_start_failure then
		local ok, job_id = pcall(jobstart)
		if not ok or job_id <= 0 then
			terminal.job_id = nil
			return false, ok and "jobstart returned " .. job_id or tostring(job_id):gsub("\nstack traceback:.*", "")
		end
		terminal.job_id = job_id
	else
		local ok, job_id = pcall(jobstart)
		if not ok or job_id <= 0 then
			if cleanup_on_failure then
				cleanup_on_failure()
			end
			if not ok then
				error(job_id, 0)
			end
		end
		terminal.job_id = job_id
		assert(terminal.job_id > 0, "Failed to start terminal job")
	end
	vim.bo[bufnr].filetype = filetype
	vim.bo[bufnr].buflisted = false
	if terminal.on_create then
		terminal.on_create(terminal)
	end
	return true
end

local function report_start_failure(terminal, reason, preserve_buffer)
	if not preserve_buffer then
		terminal:shutdown()
	end
	terminal.on_start_failure(reason)
end

---Start the job in the background, reusing the buffer while it is valid.
function Terminal:spawn()
	local reused = has_buffer(self)
	if not reused then
		create_buffer(self)
	end
	local started, reason = start(self, not reused and function()
		self:shutdown()
	end or nil)
	if not started then
		report_start_failure(self, reason, reused)
	end
end

---Show the terminal in the host window, starting a job first when it has no buffer. When the job cannot start,
---the host shows again what it showed before, and the failure goes to `on_start_failure`.
---@return boolean shown false when the job could not start
function Terminal:open()
	local created = not has_buffer(self)
	if created then
		create_buffer(self)
	end
	local previous = host.current()
	host.show(self)
	if created then
		local started, reason = start(self)
		if not started then
			if previous and previous ~= self and has_buffer(previous) then
				host.show(previous)
			end
			report_start_failure(self, reason)
			return false
		end
	end
	if self.on_open then
		self.on_open(self)
	end
	return true
end

---Close the host window when it shows this terminal.
function Terminal:close()
	if self:is_open() then
		host.hide()
		vim.cmd.stopinsert()
	end
end

function Terminal:toggle()
	if self:is_open() then
		self:close()
	else
		self:open()
	end
end

---Close the window and delete the buffer, which stops the job.
function Terminal:shutdown()
	if self:is_open() then
		self:close()
	end
	if has_buffer(self) then
		vim.api.nvim_buf_delete(self.bufnr, { force = true })
	end
	self.bufnr = nil
end

return M
