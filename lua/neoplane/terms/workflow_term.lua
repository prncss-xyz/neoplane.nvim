local M = {}

local host = require("neoplane.terms.host")
local window = require("neoplane.terms.window")

---What a workflow uses of its term.
---@class neoplane.WorkflowConsole
---@field write fun(text: string) appends `text` to the output
---@field run async fun(cmd: string[], opts: { cwd: string, env?: table<string, string> }): integer runs a process without stdin or controlling terminal, showing its output as it comes, and returns its exit code. Raises when it cannot start, or when the term is killed before it ends

---The work of a term without a terminal, run in a `vim.async` task. It succeeds when it returns and fails when it raises.
---A `true` result keeps open on success a term that `keep_on_error` would close.
---@alias neoplane.Workflow async fun(console: neoplane.WorkflowConsole): boolean?

---Create the term of `item`, a read-only buffer showing the output of `item.workflow`.
---Killing the term or deleting its buffer stops the process `console.run` is running and starts no other one. The workflow
---still ends by itself, so work it does outside `console.run` is never cut short. Its outcome is `killed` when that made it
---fail. The term then goes away; a kill made after the end removes it at once.
---@param item table
---@param send fun(event: table)
---@return table term
---@return fun() run starts the workflow, once `item` is listed
function M.create(item, send, preview)
	local view = preview or setmetatable({ bufnr = vim.api.nvim_create_buf(false, true) }, { __index = host.index({}) })
	local bufnr = view.bufnr
	local term = { status_changed_at = os.time(), url = {} }
	local closes_on_exit = require("neoplane.terms.closes_on_exit")(item.exit_policy or "keep")
	local detached, ended, killed, dismissed = false, false, false, false
	local job
	vim.api.nvim_buf_set_name(bufnr, "neoplane://workflow/" .. bufnr .. "/" .. item.display_name)
	vim.bo[bufnr].bufhidden = "hide"
	vim.bo[bufnr].modifiable = false

	local output = require("neoplane.terms.output").reader(bufnr, function()
		return true
	end)

	local function write(text)
		if not vim.api.nvim_buf_is_loaded(bufnr) then
			return
		end
		local lines = vim.split(text:gsub("\r\n", "\n"):gsub("\r", "\n"), "\n", { plain = true })
		local last = vim.api.nvim_buf_line_count(bufnr)
		local shown = view.window
		local follows = shown and vim.api.nvim_win_get_cursor(shown)[1] == last
		lines[1] = vim.api.nvim_buf_get_lines(bufnr, last - 1, last, false)[1] .. lines[1]
		vim.bo[bufnr].modifiable = true
		vim.api.nvim_buf_set_lines(bufnr, last - 1, last, false, lines)
		vim.bo[bufnr].modifiable = false
		if follows then
			vim.api.nvim_win_set_cursor(shown, { vim.api.nvim_buf_line_count(bufnr), 0 })
		end
	end

	local function fail_if_killed()
		if killed then
			error(item.display_name .. " was killed", 0)
		end
	end

	local function run_process(cmd, opts)
		fail_if_killed()
		local last = "\n"
		local function receive(_, data)
			local text = table.concat(data, "\n")
			last = text ~= "" and text:sub(-1) or last
			write(text)
		end
		local code = vim.async.await(function(done)
			job = vim.fn.jobstart(cmd, {
				cwd = opts.cwd,
				env = opts.env,
				stdin = "null",
				on_stdout = receive,
				on_stderr = receive,
				on_exit = function(_, exit_code)
					job = nil
					done(exit_code)
				end,
			})
		end)
		if last ~= "\n" then
			write("\n")
		end
		fail_if_killed()
		return code
	end

	local function hide()
		if view.window then
			host.hide()
		end
	end

	function term:focus()
		if not detached then
			host.show(view)
			send({ type = "focus" })
		end
	end

	function term:toggle()
		if view.window then
			host.hide()
		else
			self:focus()
		end
	end

	function term:is_in_view()
		return window.is_in_view(view.window)
	end

	function term:dispose()
		hide()
		if not detached then
			vim.api.nvim_buf_delete(bufnr, { force = true })
		end
	end

	---Undo a start that failed while showing the term: the host shows `previous` again, as for a terminal, and the buffer
	---goes. Whatever these raise, the other steps go on.
	---@param previous? neoplane.Hosted what the host showed before
	function term:undo_start(previous)
		if view.window then
			pcall(host.restore, previous, view)
		end
		pcall(hide)
		if not detached then
			pcall(vim.api.nvim_buf_delete, bufnr, { force = true })
		end
	end

	local function stop()
		killed = true
		if job then
			vim.fn.jobstop(job)
		end
	end

	function term:kill(retired, merging)
		if ended then
			return self:dispose()
		end
		dismissed = dismissed or not retired and not merging
		hide()
		stop()
	end

	function term:read(opts, cb)
		cb(output.lines(opts.len))
	end

	function term:put() end
	function term:restart() end

	vim.api.nvim_create_autocmd("BufUnload", {
		buffer = bufnr,
		callback = function()
			vim.schedule(function()
				if vim.api.nvim_buf_is_valid(bufnr) and not vim.api.nvim_buf_is_loaded(bufnr) then
					vim.api.nvim_buf_delete(bufnr, { force = true })
				end
			end)
		end,
	})
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = bufnr,
		once = true,
		callback = function()
			detached = true
			if ended then
				send({ type = "detach", dismissed = dismissed })
			else
				dismissed = true
				stop()
			end
		end,
	})
	vim.keymap.set("n", "q", hide, { buffer = bufnr, silent = true })

	local function run_workflow()
		local ok, result = pcall(function()
			send({ type = "status", value = "working", visible = true })
			return item.workflow({ write = write, run = run_process })
		end)
		local reason
		if not ok then
			reason = tostring(result):gsub("\nstack traceback:.*", "")
			write(reason .. "\n")
		end
		local value = ok and "success" or killed and "killed" or "failure"
		local reported, report_error = pcall(send, { type = "status", value = value, ended = true })
		ended = true
		if detached then
			send({ type = "detach", dismissed = dismissed })
		elseif killed or closes_on_exit(ok and not result and 0 or 1) then
			term:dispose()
		end
		if ok and item.on_success then
			item.on_success(output)
		elseif not ok and item.on_failure then
			item.on_failure(1, reason)
		elseif not ok and not killed then
			vim.notify(reason, vim.log.levels.ERROR, { title = item.display_name })
		end
		if not reported then
			error(report_error, 0)
		end
	end

	local function run()
		vim.async
			.run(function()
				send({ type = "processing", value = true })
				local ok, err = pcall(run_workflow)
				send({ type = "processing", value = false })
				if not ok then
					error(err, 0)
				end
			end)
			:raise_on_error()
	end
	return term, run
end

return M
