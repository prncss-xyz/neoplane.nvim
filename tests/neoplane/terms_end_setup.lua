local setup = dofile("tests/neoplane/terms_setup.lua")
local child, T = setup.child, setup.T

T["ending a term"] = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.lua([==[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				package.loaded["neoplane.helpers.ensure_dir"] = { ensure_dir = function() end }
				package.loaded["neoplane.git"] = { ensure_worktree = function(_, callback) callback(true) end }
				dir = vim.fn.tempname()
				vim.fn.mkdir(dir, "p")
				log, notified = {}, {}
				on_status, on_working_change, on_failure, on_event = nil, nil, nil, nil
				require("neoplane").setup({
					dirs = { projects = dir .. "/projects", artifacts = dir .. "/artifacts" },
					rooter_patterns = { ".git" },
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					on_status = function(item)
						table.insert(log, "on_status " .. item.status)
						if on_status then on_status(item) end
					end,
					on_working_change = function(working)
						table.insert(log, "on_working_change " .. tostring(working))
						if on_working_change then on_working_change(working) end
					end,
				})
				terms = require("neoplane.terms")
				active = require("neoplane.terms.artifacts.active")
				package.loaded["neoplane.terms.term_panel"] = {
					open = function(items, subscribe)
						history = items
						subscribe(function(event, item)
							last = item
							if vim.tbl_contains({ "create", "status", "detach" }, event.type) then
								local value = event.type == "status" and " " .. event.value .. (event.ended and " ended" or "") or ""
								table.insert(log, event.type .. value)
								assert(item.status == event.value or event.type ~= "status")
								if on_event then on_event(event, item) end
							end
						end)
					end,
				}
				terms.raise_panel()
				function start(opts)
					local definition = vim.tbl_extend("force", {
						key = "job",
						cmd = "cat; sleep 1",
						cmd_expanded = true,
						cwd = dir,
						hidden = true,
						on_success = function() table.insert(log, "on_success") end,
						on_failure = function(code)
							table.insert(log, "on_failure " .. tostring(code))
							if on_failure then on_failure() end
						end,
					}, opts or {})
					definition.on_failure = definition.on_failure or nil
					terms.start(definition)
					vim.wait(20)
					return last
				end
				function report(item, state)
					item.term:handle_osc(item.term.attachment_generation, "\27]7501;state=" .. state .. "\7")
				end
				function close(item, command)
					vim.cmd((command or "bdelete!") .. " " .. item.term.terminal.bufnr)
				end
				function close_stopped(item, before_raise)
					vim.api.nvim_create_autocmd("BufUnload", {
						buffer = item.term.terminal.bufnr,
						once = true,
						callback = function()
							if before_raise then before_raise() end
							error("autocmd failed")
						end,
					})
					local ok, err = pcall(close, item)
					assert(not ok and err:find("autocmd failed"), err)
				end
				delete_with = {
					delete = function(bufnr) vim.api.nvim_buf_delete(bufnr, { force = true }) end,
					unload = function(bufnr) vim.api.nvim_buf_delete(bufnr, { force = true, unload = true }) end,
					["bdelete!"] = function(bufnr) vim.cmd("bdelete! " .. bufnr) end,
				}
				pause_with = {
					wait = function() vim.wait(10) end,
					sleep = function() vim.cmd("sleep 10m") end,
				}
				function hide(item)
					vim.api.nvim_win_close(item.term.terminal.window, true)
				end
				function finish(item, code)
					vim.api.nvim_chan_send(item.term.terminal.job_id, code .. "\n")
				end
				function logged(entry)
					return vim.tbl_count(vim.tbl_filter(function(value) return value == entry end, log))
				end
				function wait_for(entry)
					assert(vim.wait(3000, function() return logged(entry) > 0 end, 5), entry .. " missing: " .. vim.inspect(log))
				end
				function is_listed(item)
					return #history.filter(function(candidate) return candidate == item end) == 1
				end
				function is_running(item)
					local job_id = item.term.terminal.job_id
					return vim.fn.jobwait({ job_id }, 0)[1] == -1
				end
				function expect(actual, expected)
					assert(vim.deep_equal(actual, expected), vim.inspect({ actual = actual, expected = expected }))
				end
				reads = {}
				function read_output(output)
					table.insert(log, "on_success")
					table.insert(reads, { output.lines(10), output.last_line() })
				end
				function wait_for_line(bufnr, line)
					assert(vim.wait(3000, function()
						return vim.tbl_contains(vim.api.nvim_buf_get_lines(bufnr, 0, -1, true), line)
					end, 5), line .. " missing")
				end
				print_lines = "echo one; echo two; "
				exit_on_hangup = "trap 'exit 0' HUP; " .. print_lines .. "while :; do sleep 0.02; done"
				function wait_for_exit(item, pause)
					local job_id = item.term.terminal.job_id
					for _ = 1, 500 do
						pause()
						if item.term.jobs[job_id] == false then return pause() end
					end
					error("The job did not exit")
				end
				function quit_after(file, code)
					return "trap 'while ! test -e " .. file .. "; do sleep 0.02; done; exit " .. code .. "' HUP; echo ready; "
						.. "while :; do sleep 0.02; done"
				end
				function allow_exit(file) vim.fn.writefile({}, dir .. "/" .. file) end
				function wait_until_ready(item)
					assert(vim.wait(3000, function()
						return vim.api.nvim_buf_get_lines(item.term.terminal.bufnr, 0, 1, false)[1] == "ready"
					end, 5))
				end
				function hold_next_exit()
					local jobstart, deliver = vim.fn.jobstart, nil
					vim.fn.jobstart = function(cmd, opts)
						vim.fn.jobstart = jobstart
						local on_exit = opts.on_exit
						opts.on_exit = function(job_id, code)
							deliver = function() on_exit(job_id, code) end
						end
						return jobstart(cmd, opts)
					end
					return function()
						assert(vim.wait(60000, function() return deliver end, 5), "The held job did not exit")
						deliver()
					end
				end
				function wait_until_launched()
					while not vim.uv.fs_stat(dir .. "/launched") do vim.uv.sleep(5) end
				end
				launch_cat = "touch launched; exec cat"
				fail_on_hangup = "trap 'exit 5' HUP; echo ready; while :; do sleep 0.02; done"
				exit_with = "read -r code || sleep 1; exit $code"
				vim.v.errmsg = ""
			]==])
		end,
		post_case = function()
			child.lua([[
				vim.fn.delete(dir, "rf")
				assert(vim.v.errmsg == "", vim.v.errmsg)
			]])
		end,
	},
})

return setup
