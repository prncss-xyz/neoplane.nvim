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
---@field on_create? fun(terminal: neoplane.Terminal, exit_code?: integer) called once the job has started; `exit_code` is set when it has already exited, which `on_exit` reports next
---@field on_exit? fun(terminal: neoplane.Terminal, job_id: integer, exit_code: integer)
---@field on_start_failure? fun(reason: string) reports a job that cannot start, also because an autocmd raised while `open` first showed the buffer, or whose buffer was deleted before `on_create`; a fresh buffer is deleted so the next open retries, while a reused buffer is retained unless it was deleted; without it, starting raises instead; a background start deletes a fresh buffer and retains a reused buffer
---@field on_start_raise? fun() called right before a failed start raises
---@field discards_failed_start? fun(): boolean whether a start that raises cleans up as if it were reported

---@class neoplane.Terminal: neoplane.TerminalOpts
---@field dir string
---@field auto_scroll boolean
---@field bufnr? integer
---@field job_id? integer
---@field start_phase? "launching"|"cleaning" set while a job is being started: `launching` until `on_create` or the failure of
---the start, then `cleaning` while a failed start is undone, before it is reported
---@field window? integer set only while the buffer is displayed in the host window
local Terminal = {}
Terminal.__index = host.index(Terminal)

---@type table<integer, neoplane.Terminal>
local by_bufnr = {}

---@param opts neoplane.TerminalOpts
---@param preview? neoplane.Terminal
---@return neoplane.Terminal
function M.new(opts, preview)
	local terminal = {
		cmd = opts.cmd,
		env = opts.env,
		dir = opts.dir or vim.uv.cwd(),
		auto_scroll = opts.auto_scroll ~= false,
		close_on_exit = opts.close_on_exit,
		on_open = opts.on_open,
		on_create = opts.on_create,
		on_exit = opts.on_exit,
		on_start_failure = opts.on_start_failure,
		on_start_raise = opts.on_start_raise,
		discards_failed_start = opts.discards_failed_start,
	}
	if preview then
		for key, value in pairs(terminal) do
			preview[key] = value
		end
		return preview
	end
	return setmetatable(terminal, Terminal)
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

function M.preview()
	local terminal = setmetatable({ blank = true }, Terminal)
	create_buffer(terminal)
	vim.bo[terminal.bufnr].buftype = "nofile"
	vim.bo[terminal.bufnr].bufhidden = "hide"
	vim.bo[terminal.bufnr].modifiable = false
	return terminal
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

---Run a step of the cleanup of a failed start. An error it raises is raised again one tick later, so that the other steps and
---the report of the failure go on.
---@param step function
local function attempt(step, ...)
	local ok, err = pcall(step, ...)
	if not ok then
		vim.schedule(function()
			error(err, 0)
		end)
	end
end

---Delete the buffer of a failed start, and forget it even when an autocmd stops its deletion.
---@param terminal neoplane.Terminal
local function discard_buffer(terminal)
	attempt(terminal.close, terminal)
	if has_buffer(terminal) then
		attempt(vim.api.nvim_buf_delete, terminal.bufnr, { force = true })
	end
	terminal.bufnr = nil
end

---Start a job in the buffer of the terminal. A buffer deleted by an autocmd meanwhile makes it a failed start, whose job
---reports nothing more. An autocmd can also run the event loop and let the exit come first: it is then handled one tick after
---the start.
---@param terminal neoplane.Terminal
---@param cleanup fun() undoes a failed start before it is reported or raised
---@param cleanup_on_raise boolean whether a start whose buffer survives runs `cleanup` before it raises; otherwise the exit of a
---job that an autocmd error left running is still handled
---@param show? fun() shows the terminal before its job is launched; an error it raises fails the start
---@return boolean started false when the start failed and `on_start_failure` is set
local function start(terminal, cleanup, cleanup_on_raise, show)
	assert(not terminal.start_phase, "A job of this terminal is already starting")
	local bufnr = terminal.bufnr
	local state = "starting"
	local held_exit
	terminal.start_phase = "launching"
	local ok, job_id = pcall(function()
		if show then
			show()
		end
		return vim.api.nvim_buf_call(bufnr, function()
			return vim.fn.jobstart(terminal.cmd or vim.o.shell, {
				term = true,
				cwd = terminal.dir,
				env = terminal.env,
				on_exit = function(exited_job_id, exit_code)
					if state == "starting" then
						held_exit = { job_id = exited_job_id, code = exit_code }
					elseif state == "settled" then
						handle_exit(terminal, bufnr, exited_job_id, exit_code)
					end
				end,
				on_stdout = terminal.auto_scroll and function()
					scroll_bottom(terminal)
				end or nil,
			})
		end)
	end)
	local launched = ok and job_id > 0
	if launched and vim.api.nvim_buf_is_valid(bufnr) then
		terminal.job_id = job_id
		vim.bo[bufnr].filetype = filetype
		if vim.api.nvim_buf_is_valid(bufnr) then
			vim.bo[bufnr].buflisted = false
		end
	end
	terminal.start_phase = nil
	local deleted = not vim.api.nvim_buf_is_valid(bufnr)
	local discards = terminal.on_start_failure
		or cleanup_on_raise
		or terminal.discards_failed_start and terminal.discards_failed_start()

	if deleted or not launched and discards then
		state = "failed"
		terminal.job_id = nil
		terminal.start_phase = "cleaning"
		cleanup()
		terminal.start_phase = nil
	else
		state = "settled"
		if held_exit then
			vim.schedule(function()
				handle_exit(terminal, bufnr, held_exit.job_id, held_exit.code)
			end)
		end
	end

	if launched and not deleted then
		if terminal.on_create then
			terminal.on_create(terminal, held_exit and held_exit.code)
		end
		return true
	end
	local reason, raised
	if deleted then
		reason = "Terminal buffer deleted during startup"
		raised = reason
	elseif ok then
		reason = "jobstart returned " .. job_id
		raised = "Failed to start terminal job"
	else
		reason = tostring(job_id):gsub("\nstack traceback:.*", "")
		raised = job_id
	end
	if terminal.on_start_failure then
		terminal.on_start_failure(reason)
		return false
	end
	if terminal.on_start_raise then
		terminal.on_start_raise()
	end
	error(raised, 0)
end

---Start the job in the background, reusing the buffer while it is valid.
function Terminal:spawn()
	local reused = has_buffer(self)
	local blank = self.blank
	self.blank = nil
	if blank then
		assert(reused, "Cannot start a job in a deleted preview")
		vim.bo[self.bufnr].buftype = ""
		vim.bo[self.bufnr].modifiable = true
	end
	if not reused then
		create_buffer(self)
	end
	start(self, function()
		if blank or not reused or not has_buffer(self) then
			discard_buffer(self)
		end
	end, blank or not reused)
end

---Show the terminal in the host window, starting a job first when it has no buffer. When the start fails, the host shows
---again what it showed before, and the failure goes to `on_start_failure`. While a start whose buffer was deleted is still
---under way, or a failed start is undone, this does nothing.
---@return boolean shown false when the start failed, or is about to
function Terminal:open()
	local created = not has_buffer(self)
	if self.start_phase == "cleaning" or created and self.start_phase then
		return false
	end
	if created then
		create_buffer(self)
		local previous = host.current()
		local previous_window = previous and previous.window
		local shown
		local function cleanup()
			local deleted_view = previous_window
				and not vim.api.nvim_win_is_valid(previous_window)
				and not has_buffer(self)
			if shown or deleted_view then
				attempt(host.restore, previous, self)
			end
			discard_buffer(self)
		end
		local function show()
			shown = host.show(self)
		end
		if not start(self, cleanup, false, show) then
			return false
		end
	else
		host.show(self)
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
