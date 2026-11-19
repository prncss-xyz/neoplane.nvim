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

---@class neoplane.Terminal: neoplane.TerminalOpts
---@field dir string
---@field auto_scroll boolean
---@field bufnr? integer
---@field job_id? integer
---@field window? integer set only while the buffer is displayed in the host window
local Terminal = {}
Terminal.__index = Terminal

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
	return self.window ~= nil and vim.api.nvim_win_is_valid(self.window)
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
	if terminal.close_on_exit and terminal.close_on_exit(exit_code) and terminal.bufnr == bufnr then
		terminal:close()
		if vim.api.nvim_buf_is_loaded(bufnr) then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
	end
end

local function start(terminal)
	local bufnr = terminal.bufnr
	terminal.job_id = vim.api.nvim_buf_call(bufnr, function()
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
	assert(terminal.job_id > 0, "Failed to start terminal job")
	vim.bo[bufnr].filetype = filetype
	vim.bo[bufnr].buflisted = false
	if terminal.on_create then
		terminal.on_create(terminal)
	end
end

---Start the job in the background, reusing the buffer while it is valid.
function Terminal:spawn()
	if not has_buffer(self) then
		create_buffer(self)
	end
	start(self)
end

---Show the terminal in the host window, starting a job first when it has no buffer.
function Terminal:open()
	local created = not has_buffer(self)
	if created then
		create_buffer(self)
	end
	host.show(self)
	if created then
		start(self)
	end
	if self.on_open then
		self.on_open(self)
	end
end

---Close the host window when it shows this terminal.
function Terminal:close()
	if self:is_open() then
		host.hide()
	end
	vim.cmd.stopinsert()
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
end

return M
