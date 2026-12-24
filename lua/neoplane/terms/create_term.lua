local Term = {}
Term.__index = Term

local Terminal = require("neoplane.terms.terminal")
local attach_term = require("neoplane.terms.attach_term").attach_term
local host = require("neoplane.terms.host")
local window = require("neoplane.terms.window")
local process_alive = require("neoplane.helpers.process_alive")

local ensure_dir = require("neoplane.helpers.ensure_dir").ensure_dir
local project_dir = require("neoplane.rooter").project_dir

local function has_open_buffer(dir)
	local artifact_cwd = require("neoplane.terms.artifacts.cwd")
	for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
		local path = vim.api.nvim_buf_get_name(bufnr)
		if vim.bo[bufnr].buflisted and vim.bo[bufnr].buftype == "" and path ~= "" then
			local checkouts = artifact_cwd.resolve_all(path)
			if vim.tbl_contains(checkouts, dir) or (#checkouts == 0 and vim.fs.relpath(dir, path) ~= nil) then
				return true
			end
		end
	end
	return false
end

local function ensure_dir_without_focus(dir, require_open_buffer)
	if not vim.uv.fs_stat(dir) or (require_open_buffer and not has_open_buffer(dir)) then
		return
	end
	local current_win = vim.api.nvim_get_current_win()
	host.without_autohide(function()
		ensure_dir(dir)
	end)
	if vim.api.nvim_win_is_valid(current_win) then
		vim.api.nvim_set_current_win(current_win)
	end
end

local function parse_osc(sequence)
	return sequence:match("^\27%](%d+);([^\7\27]*)")
end

local program_states = {
	idle = "idle",
	working = "working",
	blocked = "blocked",
	done = "idle",
	error = "failure",
	clear = "idle",
}

local function osc_status(payload)
	local fields = {}
	for pair in payload:gmatch("[^:]+") do
		local key, value = pair:match("^%s*([a-z]+)%s*=%s*([A-Za-z0-9_.,+/=%-]*)%s*$")
		if key then
			if #key > 16 or (key == "app" and #value > 32) or (key == "id" and #value > 128) then
				return nil
			end
			if key == "msg" or key == "title" then
				local encoded_limit = key == "msg" and 2732 or 256
				local decoded_limit = key == "msg" and 2048 or 192
				if #value > encoded_limit then
					return nil
				end
				local ok, decoded = pcall(vim.base64.decode, value)
				if
					not ok
					or #decoded > decoded_limit
					or decoded:find("[%z\1-\31\127]")
					or decoded:find("\194[\128-\159]")
				then
					return nil
				end
			end
			fields[key] = value
		end
	end
	-- The panel represents the program itself, rather than individual child tasks.
	if fields.id ~= nil then
		return nil
	end
	return program_states[fields.state]
end

local function osc_dir(payload)
	local path = payload:match("^file://[^/]*(/.*)$")
	if not path then
		return nil
	end
	local ok, decoded = pcall(vim.uri_decode, path)
	return ok and decoded or nil
end

local function osc_notification(payload)
	local notification = payload:match("^notify;(.*)$")
	if not notification then
		return nil
	end
	local title, message = notification:match("^([^;]*);(.*)$")
	return title or "", message or notification
end

local function osc_url(payload)
	local url = payload:match("^[^;]*;(.*)$")
	return url ~= "" and url or nil
end

local shell_phases = {
	A = "prompt",
	B = "input",
	C = "output",
	D = "finished",
}

local function osc_shell(payload)
	local marker, fields = payload:match("^([ABCD]);?(.*)$")
	local phase = shell_phases[marker]
	if not phase then
		return nil
	end
	if marker ~= "D" then
		return phase
	end
	local exit_code = fields:match("^%-?%d+$") and fields
		or fields:match("^exit=(%-?%d+)")
		or fields:match(";exit=(%-?%d+)")
	return phase, exit_code
end

---@alias neoplane.ExitPolicy "close"|"keep"|"keep_on_error"|"restart"

---@type table<neoplane.ExitPolicy, fun(exit_code: integer): boolean>
local closes_on_exit = {
	close = function()
		return true
	end,
	keep = function()
		return false
	end,
	keep_on_error = function(exit_code)
		return exit_code == 0
	end,
	restart = function()
		return false
	end,
}

local shutting_down = false

vim.api.nvim_create_autocmd("ExitPre", {
	callback = function()
		shutting_down = true
	end,
})

local function report_failed_end(term, exit_code, reason)
	term.reporting_failure = true
	term.send({ type = "status", value = "failure", ended = true })
	if term.on_failure then
		term.on_failure(exit_code, reason)
	end
	term.reporting_failure = false
end

---@class neoplane.TermOpts
---@field on_success? fun(output: table) called with an output reader when the job exits with code 0
---@field on_failure? fun(exit_code: integer|nil, reason: string|nil) called when the job ends without success and does not restart: `exit_code` is set on a non-zero exit or a kill, `reason` when the job could not start

---@param opts neoplane.TermOpts|table
---@return table? term nil when `prepare` is set, `opts.on_failure` is given and the job cannot start
---@return string? reason why that job could not start; it is not reported
function Term:new(opts, send, prepare, min_runtime, notify)
	local instance = setmetatable({
		send = send,
		notify = notify,
		exit_policy = opts.exit_policy or "keep",
		on_success = opts.on_success,
		on_failure = opts.on_failure,
		cwd = opts.cwd or vim.fn.getcwd(),
		screen_manifest = opts.screen_manifest,
		osc_status = opts.osc_status,
		detect_urls = opts.detect_urls,
		min_runtime = min_runtime or 0,
		start_failed = false,
		restart_requested = false,
		kill_requested = false,
		reopen_after_restart = false,
		closed_running = false,
		dismissed = false,
		osc = { title = "", progress = "", shell_phase = "", shell_exit_code = "" },
		attachment_generation = 0,
		url = {},
	}, self)

	local constructed, start_failure = false, nil
	instance.terminal = Terminal.new({
		cmd = opts.cmd,
		env = opts.env,
		dir = instance.cwd,
		auto_scroll = opts.auto_scroll,
		close_on_exit = assert(closes_on_exit[instance.exit_policy], "Unknown exit policy: " .. instance.exit_policy),
		on_open = function()
			instance:on_open()
		end,
		on_create = function(terminal)
			instance:on_create(terminal)
		end,
		on_exit = function(terminal, job_id, exit_code)
			if terminal.job_id == job_id then
				instance:on_exit(terminal, job_id, exit_code)
			end
		end,
		on_start_failure = instance.on_failure and function(reason)
			if not constructed then
				start_failure = reason
				return
			end
			instance.start_failed = true
			report_failed_end(instance, nil, reason)
		end,
	})

	if prepare then
		instance.terminal:spawn()
		if start_failure then
			return nil, start_failure
		end
	end
	constructed = true
	vim.schedule(function()
		local terminal = instance.terminal
		if terminal and terminal.bufnr and terminal.bufnr > 0 then
			if not prepare then
				ensure_dir_without_focus(instance.cwd)
			end
			instance:attach_status(terminal)
		end
	end)

	return instance
end

---Enter terminal mode only if the terminal's buffer is current.
---@param terminal neoplane.Terminal
local function start_insert_in(terminal)
	if vim.api.nvim_get_current_buf() == terminal.bufnr then
		vim.cmd.startinsert()
	end
end

function Term:on_open()
	self.send({ type = "focus" })
	vim.schedule(function()
		start_insert_in(self.terminal)
	end)
end

function Term:on_create(terminal)
	self.started_at = vim.uv.hrtime()
	self.pid = vim.b[terminal.bufnr].terminal_job_pid
	self.follow_up = nil
	self.closed_running = false
	self:attach_status(terminal)
end

function Term:handle_osc(generation, sequence)
	if generation ~= self.attachment_generation then
		return
	end
	local command, payload = parse_osc(sequence)
	if not command then
		return
	end
	if command == "7501" then
		if not self.osc_status then
			return
		end
		if payload == "?" then
			vim.api.nvim_chan_send(self.terminal.job_id, "\27]7501;?\27\\")
		elseif #sequence <= 4096 then
			local status = osc_status(payload)
			if status then
				self.send({ type = "status", value = status, visible = self:is_in_view() == true })
			end
		end
		return
	end
	if command == "777" then
		local title, message = osc_notification(payload)
		if title then
			self.notify(title, message)
		end
		return
	end
	if command == "0" or command == "2" then
		self.osc.title = payload
		self.send({ type = "title", value = payload })
		if self.schedule_status_detection then
			self.schedule_status_detection()
		end
		return
	end
	if command == "8" then
		if not self.detect_urls then
			return
		end
		local url = osc_url(payload)
		if url then
			self.send({ type = "url", value = url })
		end
		return
	end
	if command == "9" then
		self.osc.progress = payload
		if self.schedule_status_detection then
			self.schedule_status_detection()
		end
		return
	end
	if command == "133" then
		local phase, exit_code = osc_shell(payload)
		if phase then
			self.osc.shell_phase = phase
			self.osc.shell_exit_code = exit_code or ""
			if self.schedule_status_detection then
				self.schedule_status_detection()
			end
		end
		return
	end
	if command ~= "7" then
		return
	end
	local dir = osc_dir(payload)
	if not dir then
		return
	end
	local resolved_dir = project_dir(dir)
	self.cwd = resolved_dir
	self.send({ type = "cwd", value = resolved_dir })
	-- Leave TermRequest so opening a file can trigger BufRead and FileType autocmds.
	vim.schedule(function()
		if generation ~= self.attachment_generation or self.cwd ~= resolved_dir or not self.terminal:is_open() then
			return
		end
		ensure_dir_without_focus(resolved_dir, true)
	end)
end

function Term:attach_status(terminal)
	if not terminal.bufnr or terminal.bufnr <= 0 or terminal.bufnr == self.attached_bufnr then
		return
	end
	local reported_gone = self.attached_bufnr ~= nil or self.start_failed
	self.attached_bufnr = terminal.bufnr
	self.osc.title = ""
	self.osc.progress = ""
	self.osc.shell_phase = ""
	self.osc.shell_exit_code = ""
	self.attachment_generation = self.attachment_generation + 1
	local generation = self.attachment_generation
	vim.api.nvim_create_autocmd("TermRequest", {
		buffer = terminal.bufnr,
		callback = function(event)
			self:handle_osc(generation, event.data.sequence)
		end,
	})
	vim.api.nvim_create_autocmd("TermClose", {
		buffer = terminal.bufnr,
		callback = function()
			self.closed_running = vim.v.event.status == -1
		end,
	})
	self.reset_status_detection, self.schedule_status_detection = attach_term(terminal, function(event)
		if generation == self.attachment_generation then
			if event.type == "detach" and (self.dismissed or not self.restart_requested and self:is_unfinished()) then
				event.dismissed = true
			end
			self.send(event)
		end
	end, self.screen_manifest, self.osc, self.detect_urls)
	if reported_gone then
		self.send({ type = "create" })
	end
end

---Whether the term has not ended: its job runs or was running when its buffer was deleted, or is about to start again
---by itself. A deletion that fires no `TermClose` leaves only the process to check, which Neovim may already have reaped.
---@return boolean
function Term:is_unfinished()
	return (self.follow_up and self.follow_up.automatic_restart)
		or self.closed_running
		or (self.pid ~= nil and process_alive(self.pid))
end

---Run `action` on the next tick, after an exit. It replaces the action an earlier exit, kill or restart scheduled, and
---is dropped when a job starts first.
---@param action fun()
---@param automatic_restart? boolean whether `action` starts again a job that failed by itself
function Term:schedule_follow_up(action, automatic_restart)
	local follow_up = { run = action, automatic_restart = automatic_restart == true }
	self.follow_up = follow_up
	vim.schedule(function()
		if self.follow_up ~= follow_up then
			return
		end
		self.follow_up = nil
		if self.terminal:has_buffer() then
			vim.bo[self.terminal.bufnr].modified = false
		end
		follow_up.run()
	end)
end

function Term:on_exit(terminal, job_id, exit_code)
	if shutting_down then
		return
	end
	if terminal.job_id == job_id then
		self.pid = nil
	end
	if self.restart_requested or self.kill_requested then
		local should_restart = self.restart_requested
		local failed_first_start = self.start_failed and not self.attached_bufnr and not terminal.bufnr
		self.restart_requested = false
		self.kill_requested = false
		if not should_restart and not failed_first_start and not self.retired and not self.reporting_failure and self.on_failure then
			self.reporting_failure = true
			self.on_failure(exit_code)
			self.reporting_failure = false
		end
		local reopen = self.reopen_after_restart and terminal:is_open()
		self:schedule_follow_up(function()
			if should_restart then
				self.dismissed = false
			end
			terminal:shutdown()
			if not should_restart and failed_first_start then
				self.send({ type = "detach" })
			end
			if should_restart then
				if reopen then
					ensure_dir(self.cwd)
					terminal:open()
				else
					terminal:spawn()
				end
			end
		end)
		return
	end
	local runtime = self.started_at and (vim.uv.hrtime() - self.started_at) / 1000000 or 0
	local should_restart = self.exit_policy == "restart"
		and terminal:has_buffer()
		and exit_code ~= 0
		and runtime >= self.min_runtime
	if should_restart then
		self:schedule_follow_up(function()
			if not terminal:has_buffer() then
				report_failed_end(self, exit_code)
				return
			end
			local ok, err = pcall(terminal.spawn, terminal)
			if not ok then
				self.send({ type = "status", value = "failure", ended = true })
				error(err, 0)
			end
		end, true)
	end
	local final_failure = exit_code ~= 0 and not should_restart
	if final_failure then
		self.reporting_failure = true
	end
	self.send({
		type = "status",
		value = exit_code == 0 and "success" or "failure",
		ended = not should_restart,
	})
	if exit_code == 0 and self.on_success then
		self.on_success(require("neoplane.terms.output").reader(terminal.bufnr))
	elseif final_failure and self.on_failure then
		self.on_failure(exit_code)
	end
	if final_failure then
		self.reporting_failure = false
	end
end

function Term:toggle()
	if not self.terminal:is_open() and vim.uv.fs_stat(self.cwd) then
		ensure_dir(self.cwd)
	end
	self.terminal:toggle()
end

---Show the terminal, opening it when it is not visible.
---@return boolean shown false when its job could not start
function Term:focus()
	if self.terminal:is_open() then
		return true
	end
	if vim.uv.fs_stat(self.cwd) then
		ensure_dir(self.cwd)
	end
	return self.terminal:open()
end

function Term:is_in_view()
	return window.is_in_view(self.terminal.window)
end

function Term:put(str, start_insert)
	if not self:focus() or not self.terminal.job_id then
		return
	end
	vim.schedule(function()
		vim.api.nvim_chan_send(self.terminal.job_id, "\27[200~" .. str .. "\27[201~")
		if start_insert then
			vim.schedule(function()
				start_insert_in(self.terminal)
			end)
		end
	end)
end

function Term:read(read_opts, cb)
	local terminal = self.terminal
	if not terminal:has_buffer() then
		return cb({})
	end
	local line_count = vim.api.nvim_buf_line_count(terminal.bufnr)
	if read_opts.regex == nil or read_opts.regex == "" then
		local start = math.max(0, line_count - read_opts.len)
		return cb(vim.api.nvim_buf_get_lines(terminal.bufnr, start, line_count, false))
	end

	local matcher = vim.regex(read_opts.regex)
	local lines = vim.api.nvim_buf_get_lines(terminal.bufnr, 0, line_count, false)
	local matches = vim.tbl_filter(function(line)
		return matcher:match_str(line) ~= nil
	end, lines)
	local start = math.max(1, #matches - read_opts.len + 1)
	cb(vim.list_slice(matches, start))
end

---Stop the job for the kill or restart just requested, or handle that request here when the job has already ended.
---`jobwait` delivers an exit that is still queued: `on_exit` then handles the request and clears its flag, so the flags
---are read again before calling `on_exit` a second time.
function Term:end_job()
	local job_id = self.terminal.job_id
	if job_id and vim.fn.jobwait({ job_id }, 0)[1] == -1 then
		vim.fn.jobstop(job_id)
	elseif self.restart_requested or self.kill_requested then
		self:on_exit(self.terminal, job_id, 0)
	end
end

function Term:restart()
	if self.restart_requested or self.kill_requested then
		return
	end
	if self.reset_status_detection then
		self.reset_status_detection()
	end
	self.send({ type = "status", value = "idle" })
	self.reopen_after_restart = self.terminal:is_open()
	self.restart_requested = true
	self:end_job()
end

---Stop the job and delete the buffer. Unless `retired` or `merging`, this dismisses a term that had not ended.
---@param retired? boolean end the term on purpose, without calling `on_failure`
---@param merging? boolean the merge queue ends the term, which changes nothing else
function Term:kill(retired, merging)
	if self.kill_requested or self.restart_requested then
		return
	end
	self.kill_requested = true
	self.retired = retired
	self.dismissed = self.dismissed or (not retired and not merging and self:is_unfinished())
	self:end_job()
end

return Term
