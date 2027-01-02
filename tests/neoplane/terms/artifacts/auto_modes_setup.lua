local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				root = vim.fn.tempname()
				projects = vim.fs.joinpath(root, "projects")
				artifacts = vim.fs.joinpath(root, "artifacts")
				vim.env.XDG_STATE_HOME = vim.fs.joinpath(root, "state")
				vim.fn.mkdir(artifacts, "p")
				succeeded = {}
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = artifacts },
					rooter_patterns = { ".git" },
					default_branches = { "main" },
					commands = {},
					templates = {},
					middlewares = {},
					min_runtime = 0,
					max_parallel_flows = 1,
					on_status = function() end,
					term_panel = { width = 40, keybindings = {} },
					auto_panel = { width = 40, keybindings = {} },
					git_status_icons = {},
					open_files_do_not_replace_types = {},
					tasks = {
						default_status = "ready",
						status = {
							{ name = "ready" },
							{ name = "blocked" },
							{ name = "ongoing" },
							{ name = "review" },
							{ name = "mergeable" },
							{ name = "done" },
							{ name = "cancelled" },
						},
						blocking = { status = "blocked", unblock = { "done", "cancelled" } },
					},
					steps = {
						{
							name = "plan",
							target = "plan.md",
							command = { cmd = "read -r code; exit $code # {source}", exit_policy = "close" },
							on_success = function(vars) table.insert(succeeded, vars.name) end,
						},
					},
				})
				require("neoplane.helpers.frontmatter").update = function() end
				config = require("neoplane.config")
				auto = require("neoplane.terms.artifacts.auto")
				tasks = require("neoplane.terms.artifacts.tasks")
				terms = require("neoplane.terms")
				commands = require("neoplane.terms.artifacts.commands")
				notifications = {}
				vim.notify = function(message, level)
					table.insert(notifications, { message = message, level = level })
				end
				launched = {}
				local run = commands.run
				commands.run = function(definition)
					if definition.task_path then
						table.insert(launched, vim.fs.relpath(artifacts, definition.task_path))
					end
					return run(definition)
				end
				function write(path, lines)
					local file = vim.fs.joinpath(artifacts, path)
					vim.fn.mkdir(vim.fs.dirname(file), "p")
					vim.fn.writefile(lines or (vim.endswith(file, "/plan.md") and { "---", "approved: true", "---" } or {}), file)
				end
				function delete(path)
					assert(vim.fn.delete(vim.fs.joinpath(artifacts, path)) == 0)
				end
				function refresh()
					local done = false
					tasks.refresh(function() done = true end)
					assert(vim.wait(3000, function() return done end, 5), "The index did not refresh")
				end
				function add(...)
					for _, path in ipairs({ ... }) do
						write(path)
						vim.fn.mkdir(vim.fs.joinpath(projects, vim.split(path, "/")[1], "main"), "p")
					end
					refresh()
				end
				function contents(path)
					local result = {}
					for name in vim.fs.dir(vim.fs.joinpath(artifacts, path)) do
						result[name] = vim.fn.readfile(vim.fs.joinpath(artifacts, path, name))
					end
					return result
				end
				function set_status(path, status)
					write(path, { "---", "status: " .. status, "---" })
				end
				function set_isolated(path, status)
					write(path, { "---", "isolate: true", "status: " .. (status or "ready"), "---" })
				end
				---Run a command on every task with a `go.txt`, once per variant.
				function watch_go(variants)
					config.task_commands = { {
						name = "watch", source = "task.md", auto = { "go.txt" }, variants = variants,
						command = { cmd = "read -r code; exit $code # {source}" },
					} }
				end
				local function answer_picker(pick, choice)
					local select = vim.ui.select
					vim.ui.select = function(_, _, callback) callback(choice) end
					pick()
					vim.ui.select = select
				end
				function select_mode(mode) answer_picker(auto.auto_trigger_next, mode) end
				function select_stalled_term(state) answer_picker(auto.select_stalled_term, state) end
				function term_buffers()
					local result = {}
					for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
						local path = vim.bo[bufnr].buftype == "terminal"
							and vim.api.nvim_buf_get_name(bufnr):match('# "(.*)"$')
						if path then
							table.insert(result, { bufnr = bufnr, path = vim.fs.relpath(artifacts, vim.fs.normalize(path)) })
						end
					end
					return result
				end
				function running()
					local result = {}
					for _, term in ipairs(term_buffers()) do
						if vim.fn.jobwait({ vim.bo[term.bufnr].channel }, 0)[1] == -1 then
							table.insert(result, term.path)
						end
					end
					table.sort(result)
					return result
				end
				function expect_running(...)
					local expected = { ... }
					table.sort(expected)
					local function same() return vim.deep_equal(running(), expected) end
					local reached = vim.wait(3000, same, 10)
					refresh()
					local kept = reached and not vim.wait(60, function() return not same() end, 10)
					assert(kept, vim.inspect({ expected = expected, running = running(), notifications = notifications }))
				end
				function expect_launched(...)
					assert(vim.deep_equal(launched, { ... }), vim.inspect(launched))
				end
				function answer(path, code)
					for _, term in ipairs(term_buffers()) do
						if term.path == path then
							vim.api.nvim_chan_send(vim.bo[term.bufnr].channel, code .. "\n")
						end
					end
				end
				function finish(path)
					write(vim.fs.joinpath(vim.fs.dirname(path), "plan.md"))
					answer(path, 0)
				end
				function checkout(project) return vim.fs.joinpath(projects, project, "main") end
				function start_manually(path, hidden)
					local file = vim.fs.joinpath(artifacts, path)
					local cwd = checkout(vim.split(path, "/")[1])
					local definition = commands.for_file({ cwd = cwd, file = file, steps = config.steps })[1]
					definition.hidden = hidden ~= false
					run(definition)
				end
				function is_active(path)
					return require("neoplane.terms.artifacts.active").has(vim.fs.joinpath(artifacts, path))
				end
				function is_busy(path)
					return require("neoplane.terms.artifacts.active").is_busy(vim.fs.joinpath(artifacts, path))
				end
				function kill(path)
					for _, term in ipairs(term_buffers()) do
						if term.path == path then
							vim.api.nvim_buf_delete(term.bufnr, { force = true })
						end
					end
				end
				function git(cwd, ...)
					local output = vim.fn.system({ "git", "-C", cwd, ... })
					assert(vim.v.shell_error == 0, output)
					return vim.trim(output)
				end
				function init(project)
					vim.fn.mkdir(checkout(project), "p")
					git(checkout(project), "init", "-q", "-b", "main")
					git(checkout(project), "-c", "user.name=x", "-c", "user.email=x@x", "commit", "-q", "--allow-empty", "-m", "x")
				end
				function worktree(path)
					local paths = require("neoplane.terms.artifacts.paths")
					local source = paths.source(vim.fs.joinpath(artifacts, path))
					return paths.checkout(source.project, source.branch)
				end
				---Queue the task, which has no step left to run, for a merge from its own worktree.
				function mergeable(path)
					if not vim.uv.fs_stat(vim.fs.joinpath(artifacts, path)) then write(path) end
					local folder, main = vim.fs.dirname(path), checkout(vim.split(path, "/")[1])
					if vim.fn.isdirectory(worktree(path)) == 0 then
						git(main, "worktree", "add", "-q", "-b", vim.fs.basename(worktree(path)), worktree(path))
					end
					write(folder .. "/plan.md")
					write(folder .. "/mergeable.txt", { git(main, "rev-parse", "HEAD") })
				end
				function merge_state(path)
					local state = require("neoplane.terms.artifacts.merge_queue").state({ path = vim.fs.joinpath(artifacts, path) })
					return state and state.state
				end
				function expect_merge(path, state)
					assert(vim.wait(3000, function() return merge_state(path) == state end, 5), vim.inspect({ path, merge_state(path), notifications }))
				end
				function merge_term(path)
					local name = "/merge:" .. vim.fs.basename(worktree(path))
					return vim.iter(vim.api.nvim_list_bufs()):find(function(bufnr)
						return vim.startswith(vim.api.nvim_buf_get_name(bufnr), "neoplane://workflow/")
							and vim.endswith(vim.api.nvim_buf_get_name(bufnr), name)
					end)
				end
				local merges = {}
				function end_merge(path, code)
					local checkout = worktree(path)
					assert(vim.wait(3000, function() return merges[checkout] ~= nil end))
					merges[checkout](code)
					merges[checkout] = nil
				end
				function occupied() return require("neoplane.terms.artifacts.active").occupancy().count end
				package.loaded["neoplane.terms.artifacts.rebase_workflow"] = {
					merge = function(opts, _, record)
						local code = merge_exit_code or vim.async.await(function(done)
							merges[opts.cwd] = done
						end)
						if code ~= 0 then
							error("Test merge failed with code " .. code, 0)
						end
						record(git(opts.cwd, "rev-parse", "HEAD"))
					end,
					cleanup = function() return {}, {} end,
				}
				replaced = {}
				function replace(module, name, value)
					local loaded = require(module)
					local original = loaded[name]
					loaded[name] = value
					table.insert(replaced, function() loaded[name] = original end)
				end
				function middleware(name, callback)
					package.loaded["neoplane.middlewares." .. name] = callback
					table.insert(config.middlewares, name)
				end
				function expect_stopped(reason)
					assert(vim.wait(3000, function() return not auto.is_enabled() end), "Auto mode stayed on")
					vim.wait(100)
					local stopped = vim.tbl_filter(function(item)
						return item.message:find("Auto mode stopped: step plan of .*: .*" .. reason) ~= nil
					end, notifications)
					assert(#stopped == 1 and stopped[1].level == vim.log.levels.ERROR, vim.inspect(notifications))
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(root, "rf")]])
		end,
		post_once = child.stop,
	},
})

local function each(name, values, body)
	T[name] = MiniTest.new_set({ parametrize = vim.tbl_map(function(value)
		return { value }
	end, values) })
	T[name]["test"] = body
end

return { child = child, T = T, each = each }
