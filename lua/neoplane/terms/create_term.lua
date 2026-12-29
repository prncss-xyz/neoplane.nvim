local Term = {}
Term.__index = Term

local Terminal = require("neoplane.terms.terminal")
local attach_term = require("neoplane.terms.attach_term").attach_term
local host = require("neoplane.terms.host")
local window = require("neoplane.terms.window")

local ensure_dir = require("neoplane.helpers.ensure_dir").ensure_dir
local project_dir = require("neoplane.rooter").project_dir
local text_lock = require("neoplane.helpers.text_lock")
local terminal_buffer = require("neoplane.helpers.terminal_buffer")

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

local shutting_down = false

vim.api.nvim_create_autocmd("ExitPre", {
	callback = function()
		shutting_down = true
	end,
})

---The state of one job of a term. A record without `id` stands for a job that failed to start or has not started yet, so a
---start that fails leaves nothing of the job before it.
---@class neoplane.Job
---@field id? integer
---@field bufnr? integer
---@field started_at? integer
---@field exit_status? integer known from `TermClose` or the exit, whichever comes first
---@field result? "success"|"failure"|"killed" how it ended, once reported; nil again when a restart resets the status
---@field request? "restart"|"kill" what `Term:restart` or `Term:kill` asked for, until its exit is handled
---@field stopped? boolean whether `Term:kill`, `Term:restart` or the deletion of its buffer stopped it
---@field shutdown_accepted? boolean a kill's `jobstop` succeeded or the term is already scheduling that shutdown
---@field requested_before_exit? boolean whether `Term:kill` or `Term:restart` was accepted before its exit was handled; its `on_success` is never called then
---@field closing? boolean whether its buffer closes, or closed, while it ran or was about to be restarted on request; `on_status` is not called then
---@field retired? boolean whether the kill skips `on_failure`
---@field outcome_claimed? boolean whether its `on_success` or `on_failure` was called, or its `on_failure` is about to be; a kill does not call `on_failure` then
---@field failure_reporting? boolean whether its final failure is being reported
---@field killed_during_failure_report? boolean whether a kill was accepted during that report
---@field killed_while_starting? boolean whether the kill was made while it started
---@field dismissed? boolean whether a kill or the closing of its buffer dismisses the term, until a requested restart goes ahead
---@field output? table the reader of its buffer for `on_success`, when the term has one

---@return neoplane.Job
local function unstarted_job()
	return { result = "failure" }
end

---Run `action`, then `continue` even when `action` raises; its error is raised again afterwards.
---@param action fun()
---@param continue fun()
local function run_then(action, continue)
	local ok, err = pcall(action)
	continue()
	if not ok then
		error(err, 0)
	end
end

local function complete(term, callback, ...)
	local args = table.pack(...)
	run_then(function()
		term.send({ type = "processing", value = true })
		callback(unpack(args, 1, args.n))
	end, function()
		term.send({ type = "processing", value = false })
	end)
end

local function failed_first_start(term, terminal)
	return term.start_failed and not term.attached_bufnr and not terminal.bufnr
end

---Run `report`, which reports that `job` failed, then call `on_failure`, without letting a kill made meanwhile call it
---first. When `report` raises, call `on_failure` only if a kill was accepted during the report after a first start;
---otherwise a later kill still calls it unless the first start failed.
---@param term table
---@param job neoplane.Job
---@param report fun()
---@param exit_code integer|nil
---@param reason? string
local function report_failure(term, job, report, exit_code, reason)
	job.outcome_claimed = true
	job.failure_reporting = true
	local ok, err = pcall(report)
	job.failure_reporting = nil
	if not ok and not job.killed_during_failure_report then
		job.outcome_claimed = false
		error(err, 0)
	end
	job.killed_during_failure_report = nil
	if term.on_failure then
		complete(term, term.on_failure, exit_code, reason)
	end
	if not ok then
		error(err, 0)
	end
end

local function report_failed_end(term, exit_code, reason)
	report_failure(term, term.job, function()
		term:apply_held_kill()
		term.send({ type = "status", value = "failure", ended = true })
	end, exit_code, reason)
end

---Whether the terminal's buffer lost its terminal, which Neovim closes first when it deletes the buffer. Such a buffer stays
---when an autocmd that raises stops the deletion.
---@param terminal neoplane.Terminal
---@return boolean
local function has_dead_buffer(terminal)
	return terminal:has_buffer() and not terminal_buffer.indicator(terminal.bufnr)
end

---The autocmds and scripts that are running, or "" for none: `expand()` then raises `E489` while 'verbose' is set.
---@return string
local function call_stack()
	local ok, stack = pcall(vim.fn.expand, "<stack>")
	return ok and stack or ""
end

---Whether deleting the terminal's buffer would raise because a deletion is not over: that of any buffer while Neovim
---detaches from it (`E565`), or that of this buffer while an autocmd runs the event loop (`E937`). Once neither is the case,
---the deletion is over or was stopped.
---@param terminal neoplane.Terminal
---@return boolean
local function is_deletion_blocked(terminal)
	return text_lock.is_locked() or call_stack() ~= "" and has_dead_buffer(terminal)
end

---The events whose autocmds are running, outermost first. In the call stack, Neovim names an autocmd with a translated
---message that holds its event, then its pattern. The text around the event tells it from patterns, functions and scripts.
---@return string[]
local function running_events()
	local before, between = vim.fn.gettext('%s Autocommands for "%s"'):match("^(.-)%%s(.-)%%s")
	local frame = "%.%." .. vim.pesc(before) .. "(%w+)" .. vim.pesc(between)
	return vim.iter((".." .. call_stack()):gmatch(frame)):totable()
end

---The events during which Neovim refuses to delete the buffer they are for, whether it is being deleted or only hidden.
local window_leave_events = { BufWinLeave = true, BufHidden = true }

---Whether the terminal's buffer may be leaving its last window, so that deleting it would raise `E937`: an autocmd of that
---event is running the event loop. `<abuf>` only tells the buffer of the innermost event, so an outer one always counts.
---@param terminal neoplane.Terminal
---@return boolean
local function is_leaving_last_window(terminal)
	local events = running_events()
	for index, event in ipairs(events) do
		if window_leave_events[event] and (index < #events or tonumber(vim.fn.expand("<abuf>")) == terminal.bufnr) then
			return true
		end
	end
	return false
end

---@class neoplane.TermOpts
---@field on_success? fun(output: table) called with an output reader when the job exits with code 0, unless a kill was made while the job started, or a kill made while that exit is reported calls `on_failure`. When the buffer is deleted before the call, the reader returns the output it held then
---@field on_failure? fun(exit_code: integer|nil, reason: string|nil) called when the job ends without success and does not restart: `exit_code` is set on a non-zero exit or a kill, where it is 0 when the kill was made while the job started and then stopped it; the status of a kill is `killed` rather than `failure` when the job was still running; `reason` is set when the job could not start or its buffer was deleted while it started. A job gets at most one call of `on_success` or `on_failure`

---@param opts neoplane.TermOpts|table
---@return table? term nil when `prepare` is set, `opts.on_failure` is given and the job cannot start
---@return string? reason why that job could not start; it is not reported
function Term:new(opts, send, prepare, min_runtime, notify, preview)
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
		replacing_job = false,
		awaiting_restart = false,
		job = unstarted_job(),
		---@type table<integer, neoplane.Job|false> false once the exit was handled
		jobs = {},
		osc = { title = "", progress = "", shell_phase = "", shell_exit_code = "" },
		attachment_generation = 0,
		url = {},
	}, self)

	local closes = require("neoplane.terms.closes_on_exit")(instance.exit_policy)
	local constructed, start_failure = false, nil
	instance.terminal = Terminal.new({
		cmd = opts.cmd,
		env = opts.env,
		dir = instance.cwd,
		auto_scroll = opts.auto_scroll,
		close_on_exit = function(exit_code)
			if instance:is_restarting() or not closes(exit_code) then
				return false
			end
			if not is_deletion_blocked(instance.terminal) and not is_leaving_last_window(instance.terminal) then
				return true
			end
			if not instance.follow_up then
				instance:schedule_follow_up(function()
					instance.terminal:shutdown()
				end)
			end
			return false
		end,
		on_open = function()
			instance:on_open()
		end,
		on_create = function(terminal, exit_code)
			instance:on_create(terminal, exit_code)
		end,
		on_exit = function(terminal, job_id, exit_code)
			instance:on_exit(terminal, job_id, exit_code)
		end,
		on_start_failure = instance.on_failure and function(reason)
			if not constructed then
				start_failure = reason
				return
			end
			instance.start_failed = true
			instance.job = unstarted_job()
			report_failed_end(instance, nil, reason)
		end,
		on_start_raise = function()
			instance.start_failed = not instance.terminal:has_buffer()
			if instance.held_kill then
				instance.job = unstarted_job()
				instance:apply_held_kill()
			end
		end,
		discards_failed_start = function()
			return instance.held_kill ~= nil
		end,
	}, preview)

	if prepare then
		instance.terminal:spawn()
		if start_failure then
			return nil, start_failure
		end
	end
	constructed = true
	text_lock.schedule(function()
		local terminal = instance.terminal
		if terminal:has_buffer() then
			if not prepare then
				ensure_dir_without_focus(instance.cwd)
			end
			instance:attach_status(terminal)
		end
	end)

	return instance
end

function Term:on_open()
	self.send({ type = "focus" })
	vim.schedule(function()
		terminal_buffer.start_insert(self.terminal.bufnr)
	end)
end

---@param terminal neoplane.Terminal
---@param exit_code? integer set when the job has already exited
function Term:on_create(terminal, exit_code)
	self:register_job(terminal, terminal.job_id).exit_status = exit_code
	self:attach_status(terminal)
	self:apply_held_kill()
end

---Make `job_id` the job of the term when its creation is reported, or its exit when an error of a `TermOpen` autocmd made its
---start raise while its buffer stayed.
---@param terminal neoplane.Terminal
---@param job_id integer
---@return neoplane.Job
function Term:register_job(terminal, job_id)
	local job = { id = job_id, bufnr = terminal.bufnr, started_at = vim.uv.hrtime() }
	if self.on_success then
		job.output = require("neoplane.terms.output").reader(job.bufnr, function()
			return not job.requested_before_exit and not job.outcome_claimed and (job.exit_status or 0) == 0
		end)
	end
	self.job = job
	---@type string? directory the shell of the job is in: where it starts, then what it reports, before rooting
	self.shell_dir = terminal.dir
	self.jobs[job_id] = job
	self.follow_up = nil
	return job
end

---Whether no `TermRequest` is nested in the innermost `TermClose` being handled.
---@return boolean
local function is_handling_term_close()
	local innermost
	for _, event in ipairs(running_events()) do
		if event == "TermClose" or event == "TermRequest" then
			innermost = event
		end
	end
	return innermost == "TermClose"
end

---Record that the buffer of `job`, the last one, closes while it runs, which stops it. The term is dismissed unless a restart
---was requested first or the job had already ended.
---@param job neoplane.Job
function Term:mark_closing(job)
	job.dismissed = job.dismissed or not job.result and not self:is_restarting()
	job.closing = true
	job.stopped = true
end

---Record in the last job what its `TermClose` event says while that is being handled, then return the job. Whatever reads
---the state of the job calls this first, since an autocmd that runs before the one of the term can close, kill or restart
---it, or let its exit come first; only `on_exit` reads the state of the buffer instead. When such an autocmd of another
---terminal runs the event loop, a `TermRequest` of this one still has the `v:event` of the other, so the event only counts
---when it matches the state of this terminal. A buffer closed meanwhile has no state left; the event is then its own unless
---a `TermRequest` is being handled.
---@return neoplane.Job
function Term:sync_job()
	local job = self.job
	local status = vim.v.event.status
	if status and tonumber(vim.fn.expand("<abuf>")) == job.bufnr then
		local indicator = terminal_buffer.indicator(job.bufnr)
		if status == -1 and not indicator then
			self:mark_closing(job)
		elseif status ~= -1 and (indicator == "F" or not indicator and is_handling_term_close()) then
			job.exit_status = job.exit_status or status
		end
	end
	return job
end

---Whether the buffer closes while its job runs, also when `sync_job` cannot tell: the deletion fired no `TermClose`, or an
---event nested in that `TermClose` is being handled. Within a `TermClose` that reports the exit of a job, that job may be this
---one, so the answer is no.
---@return boolean
function Term:is_closing_unseen()
	return self:is_job_running() and (vim.v.event.status or -1) == -1 and has_dead_buffer(self.terminal)
end

---@param value string
---@param ended? boolean
---@param notify_later? boolean whether `on_status` waits for the next tick
function Term:send_status(value, ended, notify_later)
	local closing = self:sync_job().closing
	self.send({ type = "status", value = value, ended = ended, closing = closing, notify_later = notify_later })
end

---Report how `job` ended, unless that was already done.
---@param job neoplane.Job
---@param ended boolean
---@param notify_later? boolean
function Term:report_result(job, ended, notify_later)
	if not job.result then
		job.result = job.stopped and "killed" or job.exit_status == 0 and "success" or "failure"
		self:send_status(job.result, ended, notify_later)
	end
end

---@return boolean
function Term:is_job_running()
	local job = self:sync_job()
	return job.id ~= nil and not job.exit_status and not job.result
end

---Whether a status the program reported still applies: not once its job has ended, its buffer closes or `Term:restart`
---stops it.
---@return boolean
function Term:accepts_program_status()
	return self:is_job_running() and not self.job.closing and self.job.request ~= "restart"
end

---Handle an OSC sequence, which can be late and nested in the `TermClose` of its own job: what that says is recorded before
---a callback can close the buffer.
---@param generation integer
---@param sequence string
function Term:handle_osc(generation, sequence)
	if generation ~= self.attachment_generation then
		return
	end
	self:sync_job()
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
			if status and self:accepts_program_status() then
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
	self.shell_dir = dir
	self.cwd = resolved_dir
	self.send({ type = "cwd", value = resolved_dir })
	-- Leave TermRequest so opening a file can trigger BufRead and FileType autocmds.
	text_lock.schedule(function()
		if generation ~= self.attachment_generation or self.cwd ~= resolved_dir or not self.terminal:is_open() then
			return
		end
		ensure_dir_without_focus(resolved_dir, true)
	end)
end

---Forget what the last job reported through OSC sequences, in the table that the status detection shares.
function Term:clear_osc()
	for field in pairs(self.osc) do
		self.osc[field] = ""
	end
end

function Term:attach_status(terminal)
	if terminal.bufnr == self.attached_bufnr then
		return
	end
	local reported_gone = self.attached_bufnr ~= nil or self.start_failed
	self.attached_bufnr = terminal.bufnr
	self.awaiting_restart = false
	self:clear_osc()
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
			self:sync_job()
		end,
	})
	self.reset_status_detection, self.schedule_status_detection = attach_term(terminal, function(event)
		if generation ~= self.attachment_generation then
			return
		end
		if event.type == "detach" then
			self:on_detach()
		elseif event.type ~= "status" or self:accepts_program_status() then
			self.send(event)
		end
	end, self.screen_manifest, self.osc, self.detect_urls)
	if reported_gone then
		self.send({ type = "create" })
	end
end

---Whether the term has not ended: its job runs or starts, or is about to start again by itself.
---@return boolean
function Term:is_unfinished()
	return self:is_job_running()
		or self.terminal.start_phase == "launching"
		or self.follow_up ~= nil and self.follow_up.automatic_restart
end

---Whether `Term:restart` is stopping the job or about to start the next one.
---@return boolean
function Term:is_restarting()
	return self.job.request == "restart" or self.follow_up ~= nil and not self.job.result
end

---Whether a kill is stopping the job or is already shutting down its terminal, rather than restarting it.
function Term:has_accepted_shutdown()
	return self.job.shutdown_accepted == true and not self:is_restarting()
end

---Report how a job ended whose buffer closed before its exit was handled, then the detachment. Neovim allows no window
---change here, so `on_status` waits when the job ended by itself; it is not called when the closing stopped the job. A first
---start whose buffer closes reports only its failure.
function Term:on_detach()
	local job = self:sync_job()
	if self.terminal.start_phase == "launching" and not job.id then
		self.attachment_generation = self.attachment_generation + 1
		self.attached_bufnr = nil
		return
	end
	local restarting = self:is_restarting()
	local held_dismissal = self.held_kill ~= nil and self.held_kill.dismisses
	job.dismissed = job.dismissed or not restarting and (job.closing or held_dismissal or self:is_unfinished())
	self.attachment_generation = self.attachment_generation + 1
	if restarting then
		job.closing = true
	elseif not job.result then
		job.stopped = job.stopped or not job.exit_status
		job.closing = job.stopped
	end
	run_then(function()
		if not restarting then
			self:report_result(job, true, not job.stopped or nil)
		end
	end, function()
		self.awaiting_restart = self:is_restarting() or self.replacing_job
		local dismissed = not self.awaiting_restart and job.dismissed
		self.send({ type = "detach", dismissed = dismissed or nil, restarting = self.awaiting_restart or nil })
	end)
end

---Run `action` on the next tick, after an exit, or once the deletion of a buffer or the start of a job is over: an autocmd or
---an `on_detach` callback that runs the event loop meanwhile lets that tick come first. Except for an automatic restart,
---which reuses the buffer, `action` also waits for the autocmds of the buffer leaving its last window. It replaces the action
---an earlier exit, kill or restart scheduled, and is dropped when a job starts first.
---@param action fun()
---@param automatic_restart? boolean whether `action` starts again a job that failed by itself
function Term:schedule_follow_up(action, automatic_restart)
	local follow_up = { run = action, automatic_restart = automatic_restart == true }
	self.follow_up = follow_up
	text_lock.schedule(function()
		if self.follow_up ~= follow_up then
			return
		end
		self.follow_up = nil
		if self.terminal:has_buffer() then
			vim.bo[self.terminal.bufnr].modified = false
		end
		follow_up.run()
	end, function()
		return self.terminal.start_phase ~= nil
			or is_deletion_blocked(self.terminal)
			or not follow_up.automatic_restart and is_leaving_last_window(self.terminal)
	end)
end

---Report that no job follows a `detach` sent with `restarting`: the restart failed, or a kill replaced it.
---@param dismissed? boolean whether a kill or the closing of the buffer dismisses the term, which that `detach` did not say
function Term:abandon_restart(dismissed)
	if self.awaiting_restart then
		self.awaiting_restart = false
		self.send({ type = "restart_failed", dismissed = dismissed or nil })
	end
end

---Restart or end the term as requested, now that `job` has exited.
---@param terminal neoplane.Terminal
---@param job neoplane.Job
---@param exit_code integer
function Term:follow_request(terminal, job, exit_code)
	if job.request == "restart" then
		job.request = nil
		self:schedule_follow_up(function()
			local reopen = terminal:is_open()
			self.job = unstarted_job()
			self.replacing_job = true
			run_then(function()
				terminal:shutdown()
				if reopen then
					ensure_dir(self.cwd)
					terminal:open()
				else
					terminal:spawn()
				end
			end, function()
				self.replacing_job = false
				self:abandon_restart(job.dismissed or self.job.dismissed)
			end)
		end)
		return
	end
	local first_start_failed = failed_first_start(self, terminal)
	job.shutdown_accepted = true
	self:schedule_follow_up(function()
		job.request = nil
		terminal:shutdown()
		self:abandon_restart(job.dismissed)
		if first_start_failed then
			self.send({ type = "detach", dismissed = job.dismissed or nil })
		end
	end)
	run_then(function()
		self:report_result(job, true)
	end, function()
		if not first_start_failed and not job.retired and not job.outcome_claimed and self.on_failure then
			job.outcome_claimed = true
			complete(self, self.on_failure, job.killed_while_starting and job.stopped and 0 or exit_code)
		end
		job.request = nil
	end)
end

---Handle the exit of a job. When an autocmd runs the event loop while the buffer of a running job is being deleted, the
---exit comes before the deletion ends: the buffer is still valid then, but has no terminal.
---@param terminal neoplane.Terminal
---@param job_id integer
---@param exit_code integer
function Term:on_exit(terminal, job_id, exit_code)
	if shutting_down then
		return
	end
	local job = self.jobs[job_id] or self:register_job(terminal, job_id)
	self.jobs[job_id] = false
	local ended = job.exit_status ~= nil
	job.exit_status = exit_code
	if job ~= self.job then
		return
	end
	local dead_buffer = has_dead_buffer(self.terminal)
	if dead_buffer and not ended then
		self:mark_closing(job)
	end
	if job.request then
		self:follow_request(terminal, job, exit_code)
		return
	end
	local should_restart = not job.result
		and not dead_buffer
		and self.exit_policy == "restart"
		and exit_code ~= 0
		and (vim.uv.hrtime() - job.started_at) / 1000000 >= self.min_runtime
	if should_restart then
		self:schedule_follow_up(function()
			if not terminal:has_buffer() then
				report_failed_end(self, exit_code)
				return
			end
			self:clear_osc()
			if self.reset_status_detection then
				self.reset_status_detection()
			end
			local ok, err = pcall(terminal.spawn, terminal)
			if not ok then
				self.send({ type = "status", value = "failure", ended = true })
				error(err, 0)
			end
		end, true)
		self:report_result(job, false)
		return
	end
	if exit_code ~= 0 then
		report_failure(self, job, function()
			self:report_result(job, true)
		end, exit_code)
		return
	end
	self:report_result(job, true)
	if not job.outcome_claimed then
		job.outcome_claimed = true
		if self.on_success then
			complete(self, self.on_success, job.output)
		end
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
	if self:focus() then
		self:send_input(str, start_insert)
	end
end

function Term:send_input(str, start_insert)
	local job_id = self.terminal.job_id
	if not job_id or self.job.request == "kill" then
		return
	end
	vim.schedule(function()
		if self.terminal.job_id ~= job_id or self.job.request == "kill" then
			return
		end
		vim.api.nvim_chan_send(job_id, "\27[200~" .. str .. "\27[201~")
		if start_insert then
			vim.schedule(function()
				terminal_buffer.start_insert(self.terminal.bufnr)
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

---Stop the job for the kill or restart just requested, or handle that request here when its exit was already handled.
---An exit that is still queued handles the request itself, within `jobwait` or later.
function Term:end_job()
	local job = self.job
	if not self.jobs[job.id] then
		self:follow_request(self.terminal, job, 0)
	elseif vim.fn.jobwait({ job.id }, 0)[1] == -1 then
		job.stopped = true
		local killing = job.request == "kill"
		local stopped = vim.fn.jobstop(job.id)
		if killing and stopped == 1 then
			job.shutdown_accepted = true
		end
	end
end

---Make `request` the request of `job`. An exit not handled yet follows it, and a later request does not change that.
---@param job neoplane.Job
---@param request "restart"|"kill"
function Term:accept_request(job, request)
	job.request = request
	if self.jobs[job.id] then
		job.requested_before_exit = true
	end
end

---Stop the job and start it again. The restart goes ahead even when a user callback raises on the `idle` status. That
---callback can also let the job exit, or start the next one: neither is stopped then. The term is shown again when it is
---shown right before the next job starts.
function Term:restart()
	local job = self:sync_job()
	if job.request or self.held_kill then
		return
	end
	if self:is_closing_unseen() then
		self:mark_closing(job)
	end
	self:accept_request(job, "restart")
	job.result = nil
	self.follow_up = nil
	if self.reset_status_detection then
		self.reset_status_detection()
	end
	run_then(function()
		self:send_status("idle")
	end, function()
		if self.job == job and job.request == "restart" then
			self:end_job()
		end
	end)
end

---Stop the job and delete the buffer. A running job ends with the status `killed`; an ended one keeps its status.
---`on_failure` is not called when the job's `on_success` or `on_failure` already was.
---Unless `retired` or `merging`, this dismisses a term that had not ended.
---While a job starts or its failed start is undone, the kill is held until the start is over. When that start fails, only its
---failure is reported.
---@param retired? boolean end the term on purpose, without calling `on_failure`
---@param merging? boolean the merge queue ends the term, which changes nothing else
function Term:kill(retired, merging)
	local job = self:sync_job()
	if job.request then
		return
	end
	if self.terminal.start_phase then
		self.held_kill = self.held_kill
			or { retired = retired, merging = merging, dismisses = not retired and not merging }
		return
	end
	self:accept_request(job, "kill")
	if job.failure_reporting and not failed_first_start(self, self.terminal) then
		job.killed_during_failure_report = true
	end
	job.retired = retired
	job.dismissed = job.dismissed or not retired and not merging and self:is_unfinished()
	self:end_job()
end

---Kill the term if that was requested while its job started, now that the start is over.
function Term:apply_held_kill()
	local held = self.held_kill
	if held then
		self.held_kill = nil
		self.job.killed_while_starting = true
		self.job.dismissed = held.dismisses
		self:kill(held.retired, held.merging)
	end
end

return Term
