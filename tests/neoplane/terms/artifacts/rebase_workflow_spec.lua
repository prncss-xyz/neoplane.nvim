local child = MiniTest.new_child_neovim()
local other = MiniTest.new_child_neovim()
local root
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			root = vim.fn.tempname()
			child.lua(
				[[
				vim.opt.rtp:prepend(vim.fn.getcwd())
				root = ...
				projects = root .. "/projects"
				artifacts = root .. "/artifacts"
				main = projects .. "/example/main"
				folder = artifacts .. "/example/scope/fix integration"
				file = folder .. "/task.md"
				vim.env.XDG_STATE_HOME = root .. "/state"
				vim.env.GIT_CONFIG_GLOBAL = "/dev/null"
				vim.env.GIT_EDITOR = "false"
				vim.fn.mkdir(main, "p")
				vim.fn.mkdir(folder, "p")
				vim.fn.writefile({ "Test the Git workflow." }, file)
				function git(cwd, ...)
					local result = vim.system({ "git", "-C", cwd, ... }, { text = true }):wait()
					assert(result.code == 0, result.stderr)
					return vim.trim(result.stdout)
				end
				function write(path, ...)
					vim.fn.mkdir(vim.fs.dirname(path), "p")
					vim.fn.writefile({ ... }, path)
				end
				function script(path, ...)
					write(path, "#!/bin/sh", ...)
					assert(vim.uv.fs_chmod(path, 448))
					return path
				end
				function commit(cwd, name, contents, message)
					write(cwd .. "/" .. name, contents)
					git(cwd, "add", "--", name)
					git(cwd, "commit", "-qm", message or name)
					return git(cwd, "rev-parse", "HEAD")
				end
				function hook(name, ...)
					script(root .. "/hooks/" .. name, ...)
					git(main, "config", "core.hooksPath", root .. "/hooks")
				end
				git(main, "init", "-qb", "main")
				git(main, "config", "user.name", "Test")
				git(main, "config", "user.email", "test@example.com")
				write(main .. "/other.txt", "base")
				git(main, "add", "other.txt")
				base = commit(main, "shared.txt", "base", "base")
				successes, notices, infos = {}, {}, {}
				vim.notify = function(message, level)
					if level > vim.log.levels.INFO then
						table.insert(notices, { message, level })
					else
						table.insert(infos, message)
					end
				end
				require("neoplane").setup({
					dirs = { projects = projects, artifacts = artifacts },
					default_branches = { "main" },
					agents = { { name = "agy" }, { name = "controlled", command = { env = { TASK = "{artifacts}" } } } },
					middlewares = {},
					commands = {},
					templates = {},
					steps = {},
					tasks = { default_status = "ready", status = { { name = "ready" } } },
					on_status = function() end,
					task_commands = {
						{ name = "rebase", fork = "required", command = { tag = "rebase", onto = "{source_branch}", confirm = true } },
					},
					merge = {
						on_success = function(vars, output)
							table.insert(successes, {
								vars = vars,
								output = output.lines(100),
								recorded = vim.fn.filereadable(folder .. "/merged.txt") == 1 and vim.fn.readfile(folder .. "/merged.txt")[1],
							})
						end,
					},
				})
				config = require("neoplane.config")
				local paths = require("neoplane.terms.artifacts.paths")
				branch = paths.source(file).branch
				worktree = paths.checkout("example", branch)
				task = { path = file, cwd = folder, project = "example", parts = { "example", "scope", "fix integration" } }
				git(main, "worktree", "add", "-qb", branch, worktree, base)
				git_dir = git(worktree, "rev-parse", "--absolute-git-dir")
				index = main .. "/.git/index"

				agent_calls = root .. "/agent-calls"
				agent_actions = {}
				local agent = script(root .. "/agent",
					"set -eu",
					'echo "agent output in $PWD"',
					'echo "$PWD $TASK" >> "$2"',
					'case "$1" in',
					'credit) echo "No credits remaining" >&2; exit 9 ;;',
					'unresolved) exit 0 ;;',
					'markers) git add -A; exit 0 ;;',
					'hang) sleep 60 ;;',
					'theirs) git checkout --quiet --ours . && git add -A; exit 0 ;;',
					'continue) git checkout --quiet --theirs . && git add -A && GIT_EDITOR=true git rebase --continue || true; exit 0 ;;',
					'move) git -C "$3" commit --quiet --allow-empty -m "Concurrent target commit" ;;',
					'switch) git -C "$3" switch --quiet alternative ;;',
					'edit) echo edited > "$3/other.txt" ;;',
					'add) echo new > "$3/new.txt" ;;',
					'touch) touch -d 2020-01-01 "$3/shared.txt" "$3/other.txt" ;;',
					'esac',
					'git diff --name-only --diff-filter=U | while read -r path; do',
					'echo "resolved $(cat "$path" | grep -c .) lines" > "$path"',
					'git add -- "$path"',
					'done')
				package.preload["neoplane.agents.controlled"] = function()
					return {
						headless = function(opts)
							assert(opts.cwd == worktree and opts.artifact_dir == folder)
							assert(vim.deep_equal(opts.git_dirs, { git_dir, main .. "/.git" }), vim.inspect(opts.git_dirs))
							assert(opts.prompt:find("stage the resolutions", 1, true))
							return { agent, table.remove(agent_actions, 1) or "resolve", agent_calls, main }
						end,
					}
				end
				function calls()
					return vim.fn.filereadable(agent_calls) == 1 and #vim.fn.readfile(agent_calls) or 0
				end
				function select_agent(name)
					local select = vim.ui.select
					vim.ui.select = function(_, _, done) done(name) end
					require("neoplane").select_agent()
					vim.ui.select = select
				end
				select_agent("controlled")

				---Two task commits conflicting with the target one after the other, after one that does not.
				function setup_conflicts()
					commit(worktree, "partial.txt", "partial")
					commit(worktree, "shared.txt", "task")
					approved = commit(worktree, "other.txt", "task")
					write(main .. "/other.txt", "target")
					git(main, "add", "other.txt")
					tip = commit(main, "shared.txt", "target")
					index_before = git(main, "hash-object", index)
				end

				queue = require("neoplane.terms.artifacts.merge_queue")
				auto = require("neoplane.terms.artifacts.auto")
				terms = require("neoplane.terms")
				require("neoplane.terms.artifacts.tasks").get = function() return { task } end
				function mark()
					vim.ui.input = function(_, done) done("y") end
					require("neoplane.helpers.prompt").mark_mergeable(task)
					vim.ui.input = function() error("The merge prompted") end
				end
				function queue_tasks()
					local select = vim.ui.select
					vim.ui.select = function(_, _, done) done("merge") end
					auto.auto_trigger_next()
					vim.ui.select = select
					auto.check({ task })
				end
				function run_rebase(answer)
					local commands = require("neoplane.terms.artifacts.commands")
					local definition = assert(commands.for_file({ cwd = main, file = file, steps = config.task_commands })[1])
					vim.ui.input = function(opts, done)
						assert(opts.prompt:find("^Run .*rebase"), opts.prompt)
						done(answer)
					end
					commands.run(definition)
					return definition
				end
				function expect(check)
					assert(vim.wait(10000, check, 10), vim.inspect(notices))
				end
				function output(name)
					local buf = assert(vim.iter(vim.api.nvim_list_bufs()):find(function(bufnr)
						return vim.api.nvim_buf_get_name(bufnr):find("^neoplane://workflow/.*" .. (name or ""))
					end), "no term")
					return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
				end
				function active() return require("neoplane.terms.artifacts.active").is_busy(file) end
				---Run the task to its failure through the merge queue or the standalone command.
				function fail_through(entry)
					if entry == "queue" then
						mark()
						queue_tasks()
						expect(function() return (queue.state(task) or {}).state == "skipped" end)
					else
						run_rebase("y")
						expect(function() return #notices == 1 and not active() end)
					end
					vim.wait(50)
					assert(#notices == 1 and notices[1][2] == vim.log.levels.ERROR, vim.inspect(notices))
					assert(vim.fn.filereadable(folder .. "/merged.txt") == 0 and #successes == 0)
				end
				function assert_target_preserved()
					assert(git(main, "symbolic-ref", "HEAD") == "refs/heads/main")
					assert(git(main, "rev-parse", "refs/heads/main") == tip)
					assert(git(main, "hash-object", index) == index_before)
					assert(git(main, "status", "--porcelain") == "")
					assert(vim.fn.isdirectory(main .. "/.git/rebase-merge") == 0)
				end
				function assert_merged()
					expect(function() return #successes == 1 end)
					local result = git(main, "rev-parse", "refs/heads/main")
					assert(queue.state(task) == nil and not active())
					assert(result == vim.fn.readfile(folder .. "/merged.txt")[1])
					assert(successes[1].recorded == result and successes[1].vars.cwd == worktree)
					assert(vim.tbl_contains(successes[1].output, "Merged " .. result .. " into main"), vim.inspect(successes))
					assert(git(main, "status", "--porcelain") == "", git(main, "status", "--porcelain"))
					assert(git(main, "symbolic-ref", "HEAD") == "refs/heads/main")
					assert(#vim.fn.glob(main .. "/.git/index.*", false, true) == 0)
					return result
				end
				function assert_one_commit()
					local result = assert_merged()
					assert(git(main, "rev-list", "--parents", "-1", result) == result .. " " .. tip)
					assert(git(main, "log", "-1", "--format=%B") == "fix(scope): integration")
				end
				function assert_removed()
					assert(not vim.uv.fs_stat(worktree))
					assert(git(main, "branch", "--list", branch) == "")
				end
				---Add a submodule at the first commit it returns to both branches. Its remote also has the second one.
				function add_submodule()
					vim.env.GIT_CONFIG_COUNT = "1"
					vim.env.GIT_CONFIG_KEY_0, vim.env.GIT_CONFIG_VALUE_0 = "protocol.file.allow", "always"
					local lib = root .. "/lib"
					vim.fn.mkdir(lib, "p")
					git(lib, "init", "-qb", "main")
					git(lib, "config", "user.name", "Test")
					git(lib, "config", "user.email", "test@example.com")
					local one, two = commit(lib, "lib.txt", "1"), commit(lib, "lib.txt", "2")
					git(main, "submodule", "--quiet", "add", lib, "lib")
					git(main .. "/lib", "checkout", "-q", one)
					git(main, "add", "lib")
					git(main, "commit", "-qm", "submodule")
					tip = git(main, "rev-parse", "HEAD")
					git(worktree, "merge", "-q", "main")
					return one, two
				end
				function remote_repo()
					remote = root .. "/remote.git"
					vim.fn.mkdir(remote, "p")
					git(remote, "init", "--bare", "-qb", "trunk")
					git(main, "remote", "add", "origin", remote)
				end
				function remote_branch(name)
					return git(remote, "for-each-ref", "--format=%(objectname)", "refs/heads/" .. name)
				end
			]],
				{ root }
			)
		end,
		post_case = function()
			other.stop()
			vim.fn.delete(root, "rf")
		end,
		post_once = child.stop,
	},
})

local function each(name, cases, body)
	T[name] = MiniTest.new_set({ parametrize = cases })
	T[name]["with"] = body
end

local entries = { { "queue" }, { "standalone" } }

T["the standalone command keeps its confirmation, its need for a task worktree and its source branch"] = function()
	child.lua([[
		setup_conflicts()
		local definition = run_rebase("n")
		assert(definition.checkout_branch == branch and definition.onto == "main")
		vim.wait(50)
		assert(calls() == 0 and git(worktree, "rev-parse", "HEAD") == approved)
		run_rebase("y")
		expect(function() return not active() and output("rebase"):find("Rebase completed.", 1, true) end)
		assert(calls() == 2 and #notices == 0, vim.inspect(notices))
		assert(git(worktree, "symbolic-ref", "--short", "HEAD") == branch)
		assert(git(worktree, "rev-list", "--count", tip .. "..HEAD") == "3")
		assert(git(worktree, "show", "HEAD:shared.txt"):find("^resolved") and git(worktree, "show", "HEAD:other.txt"):find("^resolved"))
		assert(output("rebase"):find("agent output in " .. worktree, 1, true))
		assert_target_preserved()
		git(main, "worktree", "remove", worktree)
		local commands = require("neoplane.terms.artifacts.commands")
		assert(#commands.for_file({ cwd = main, file = file, steps = config.task_commands }) == 0)
	]])
end

T["the standalone command rebases onto its source branch, not the merge target, and only rebases"] = function()
	child.lua([[
		config.task_commands[1].command.onto = "develop"
		local develop = projects .. "/example/develop"
		git(main, "worktree", "add", "-qb", "develop", develop, base)
		setup_conflicts()
		write(develop .. "/other.txt", "develop")
		git(develop, "add", "other.txt")
		local source_tip = commit(develop, "shared.txt", "develop")
		local develop_index = git(develop, "rev-parse", "--absolute-git-dir") .. "/index"
		local develop_index_before = git(develop, "hash-object", develop_index)
		remote_repo()
		git(worktree, "push", "-qu", "origin", branch)
		assert(git(main, "merge-base", tip, source_tip) == base)

		run_rebase("y")
		expect(function() return not active() and output("rebase"):find("Rebase completed.", 1, true) end)

		assert(calls() == 2 and #notices == 0, vim.inspect(notices))
		assert(git(worktree, "symbolic-ref", "--short", "HEAD") == branch)
		assert(git(worktree, "rev-parse", "HEAD~3") == source_tip)
		assert(git(worktree, "log", "--reverse", "--format=%s", source_tip .. "..HEAD") == "partial.txt\nshared.txt\nother.txt")
		assert(git(worktree, "merge-base", "HEAD", tip) == base)
		assert(git(worktree, "show", "HEAD:shared.txt"):find("^resolved") and git(worktree, "show", "HEAD:other.txt"):find("^resolved"))
		assert(git(worktree, "status", "--porcelain") == "")
		assert(git(develop, "hash-object", develop_index) == develop_index_before)
		assert(git(develop, "symbolic-ref", "--short", "HEAD") == "develop" and git(main, "rev-parse", "develop") == source_tip)
		assert(git(develop, "status", "--porcelain") == "" and vim.fn.readfile(develop .. "/shared.txt")[1] == "develop")
		assert_target_preserved()
		assert(vim.fn.filereadable(folder .. "/merged.txt") == 0 and #successes == 0)
		assert(remote_branch(branch) == approved)
	]])
end

T["the queue runs without merge settings, resolves each conflict and leaves one commit and no task branch"] = function()
	child.lua([[
		setup_conflicts()
		remote_repo()
		git(worktree, "push", "-qu", "origin", branch)
		config.merge = nil
		mark()
		queue_tasks()
		assert(queue.state(task).state == "running")
		expect(function() return queue.state(task) == nil end)
		local result = git(main, "rev-parse", "HEAD")
		assert(result == vim.fn.readfile(folder .. "/merged.txt")[1])
		assert(git(main, "rev-list", "--parents", "-1", result) == result .. " " .. tip)
		assert(git(main, "log", "-1", "--format=%B") == "fix(scope): integration")
		assert(git(main, "show", "HEAD:partial.txt") == "partial" and git(main, "show", "HEAD:shared.txt"):find("^resolved"))
		assert(git(main, "show", "HEAD:other.txt"):find("^resolved"))
		assert(git(main, "status", "--porcelain") == "")
		assert(vim.deep_equal(vim.fn.readfile(agent_calls), { worktree .. " " .. folder, worktree .. " " .. folder }))
		assert_removed()
		assert(remote_branch(branch) == "" and #notices == 0, vim.inspect(notices))
		assert(not pcall(output, "merge:"))
	]])
end

T["tasks with the same target merge in turn, once the target is clean"] = function()
	child.lua([[
		local paths = require("neoplane.terms.artifacts.paths")
		local other = { path = artifacts .. "/example/scope/feat other/task.md", project = "example" }
		other.cwd, other.parts = vim.fs.dirname(other.path), { "example", "scope", "feat other" }
		write(other.path, "Another task.")
		local other_branch = paths.source(other.path).branch
		local other_worktree = paths.checkout("example", other_branch)
		git(main, "worktree", "add", "-qb", other_branch, other_worktree, base)
		commit(worktree, "one.txt", "one")
		write(other.cwd .. "/mergeable.txt", commit(other_worktree, "two.txt", "two"))
		mark()
		require("neoplane.terms.artifacts.tasks").get = function() return { task, other } end
		write(main .. "/draft.txt", "draft")
		queue_tasks()
		auto.check({ task, other })
		local first = (queue.state(task).reason or queue.state(other).reason)
		assert(first == "held: dirty " .. main, first)
		assert(queue.state(task).state == "waiting" and queue.state(other).state == "waiting")
		vim.uv.fs_unlink(main .. "/draft.txt")
		local most = 0
		queue.subscribe(function()
			local running = vim.iter({ task, other }):filter(function(item)
				return (queue.state(item) or {}).state == "running"
			end)
			most = math.max(most, #running:totable())
		end)
		auto.check({ task, other })
		expect(function() return #successes == 2 end)
		assert(most == 1 and git(main, "rev-list", "--count", base .. "..main") == "2")
		assert(vim.fn.readfile(other.cwd .. "/merged.txt")[1] == git(main, "rev-parse", "main^"))
		assert(vim.fn.readfile(folder .. "/merged.txt")[1] == git(main, "rev-parse", "main"))
		assert(git(main, "show", "main:one.txt") == "one" and git(main, "show", "main:two.txt") == "two")
		assert(not vim.uv.fs_stat(worktree) and not vim.uv.fs_stat(other_worktree) and #notices == 0)
	]])
end

each(
	"running out of credits at the second conflict leaves the progress in the task worktree only",
	entries,
	function(entry)
		child.lua(
			[[
		setup_conflicts()
		agent_actions = { "resolve", "credit" }
		fail_through(...)
		assert(output():find("No credits remaining", 1, true) and output():find("exit code 9", 1, true))
		assert(vim.fn.readfile(git_dir .. "/rebase-merge/head-name")[1] == "refs/heads/" .. branch)
		assert(git(worktree, "show", "HEAD:partial.txt") == "partial")
		assert(git(worktree, "show", "HEAD:shared.txt"):find("^resolved"))
		assert(git(worktree, "diff", "--name-only", "--diff-filter=U") == "other.txt")
		assert(git(worktree, "rev-parse", branch) == approved)
		assert_target_preserved()
	]],
			{ entry }
		)
	end
)

T["a rebase continued by hand merges only once its new HEAD is approved"] = function()
	child.lua([[
		setup_conflicts()
		agent_actions = { "credit" }
		fail_through("queue")
		vim.env.GIT_EDITOR = "true"
		for _, name in ipairs({ "shared.txt", "other.txt" }) do
			write(worktree .. "/" .. name, "by hand")
			git(worktree, "add", name)
			vim.system({ "git", "-C", worktree, "rebase", "--continue" }):wait()
		end
		assert(git(worktree, "rev-parse", "HEAD") ~= approved)
		auto.check({ task })
		assert(queue.state(task).state == "skipped" and #successes == 0)
		mark()
		auto.check({ task })
		assert_one_commit()
		assert_removed()
		assert(git(main, "show", "HEAD:shared.txt") == "by hand" and calls() == 1)
	]])
end

local unresolved = {
	{ "unresolved", "Unresolved conflicts remain", "conflicted" },
	{ "markers", "Conflict markers were staged", "staged" },
	{ "continue", "moved the rebase itself", "staged" },
}
each(
	"conflicts are checked after the agent, before the rebase continues",
	vim.iter(unresolved)
		:map(function(case)
			return { { "queue", unpack(case) }, { "standalone", unpack(case) } }
		end)
		:flatten()
		:totable(),
	function(entry, action, message, state)
		child.lua(
			[[
			local entry, action, message, state = ...
			setup_conflicts()
			agent_actions = { action, "credit" }
			fail_through(entry)
			assert(notices[1][1]:find(message, 1, true) and output():find(message, 1, true), output())
			assert(calls() == 1 and vim.uv.fs_stat(git_dir .. "/rebase-merge/head-name"))
			if action ~= "continue" then
				assert((git(worktree, "diff", "--name-only", "--diff-filter=U") == "") == (state == "staged"))
			end
			assert_target_preserved()
		]],
			{ entry, action, message, state }
		)
	end
)

each("an agent that cannot resolve conflicts fails only a task that has some", entries, function(entry)
	child.lua(
		[[
		local entry = ...
		select_agent("agy")
		setup_conflicts()
		fail_through(entry)
		assert(output():find("agy does not support resolving conflicts", 1, true))
		assert(git(worktree, "diff", "--name-only", "--diff-filter=U") == "shared.txt")
		assert_target_preserved()
	]],
		{ entry }
	)
	child.lua([[
		git(worktree, "rebase", "--abort")
		git(worktree, "reset", "-q", "--hard", base)
		commit(worktree, "new.txt", "new")
		mark()
		queue_tasks()
		assert_one_commit()
	]])
end)

T["an agent that replaces the command line of neoplane or cannot start is reported"] = MiniTest.new_set({
	parametrize = { { "cmd", "does not support resolving conflicts" }, { "missing", "not executable" } },
})

T["an agent that replaces the command line of neoplane or cannot start is reported"]["with"] = function(kind, message)
	child.lua(
		[[
		local kind, message = ...
		setup_conflicts()
		if kind == "cmd" then
			config.agents[2].command = { cmd = "wrapper" }
		else
			require("neoplane.agents.controlled").headless = function() return { root .. "/missing" } end
		end
		fail_through("queue")
		assert(notices[1][1]:find(message, 1, true), notices[1][1])
		assert(git(worktree, "diff", "--name-only", "--diff-filter=U") == "shared.txt")
		assert_target_preserved()
	]],
		{ kind, message }
	)
end

T["the agent goes through the middlewares, and a middleware error is reported"] = function()
	child.lua([[
		setup_conflicts()
		config.middlewares = { "wrap" }
		package.loaded["neoplane.middlewares.wrap"] = function(item, done)
			if not item.agent then
				return item
			end
			assert(item.agent == "controlled" and item.writable_dirs == nil)
			vim.schedule(function()
				if calls() == 1 then
					return done(nil, "no isolation")
				end
				item.cmd = "echo wrapped; " .. table.concat(vim.tbl_map(vim.fn.shellescape, item.cmd), " ")
				done(item)
			end)
		end
		fail_through("queue")
		assert(output():find("wrapped\nagent output", 1, true) and notices[1][1]:find("no isolation", 1, true))
		assert(calls() == 1)
	]])
end

T["the built-in agents get their launch options, and their own isolation unless a middleware provides it"] = function()
	child.lua([[
		local options = { prompt = "fix", provider = "p", model = "m", effort = "low", git_dirs = { "/a", "/b" } }
		local sandboxed = vim.tbl_extend("force", options, { sandbox = "bwrap" })
		local function headless(name, opts)
			return table.concat(require("neoplane.agents." .. name).headless(opts), " ")
		end
		assert(headless("claude", options)
			== "claude -p --model m --effort low --permission-mode acceptEdits --allowedTools Bash --add-dir /a --add-dir /b -- fix")
		assert(headless("claude", sandboxed)
			== 'claude -p --model m --effort low --dangerously-skip-permissions --settings {"sandbox":{"enabled":false}} -- fix')
		assert(headless("codex", options)
			== 'codex exec --config model_provider="p" --model m --config model_reasoning_effort=low --sandbox workspace-write --add-dir /a --add-dir /b fix')
		assert(headless("codex", sandboxed)
			== 'codex exec --config model_provider="p" --model m --config model_reasoning_effort=low --dangerously-bypass-approvals-and-sandbox fix')
		assert(headless("pi", options) == "pi --print --no-session --provider p --model m --thinking low fix")
	]])
end

each("killing the term stops the agent and keeps the progress", {
	{ "queue", "kill" },
	{ "queue", "wipe" },
	{ "standalone", "kill" },
	{ "standalone", "wipe" },
}, function(entry, how)
	child.lua(
		[[
		local entry, how = ...
		setup_conflicts()
		agent_actions = { "hang" }
		local statuses = {}
		config.on_status = function(item) table.insert(statuses, item.status) end
		if entry == "queue" then
			mark()
			queue_tasks()
		else
			run_rebase("y")
		end
		expect(function() return calls() == 1 end)
		if how == "kill" then
			terms.kill_in_dir(worktree)
		else
			local buf = vim.iter(vim.api.nvim_list_bufs()):find(function(bufnr)
				return vim.startswith(vim.api.nvim_buf_get_name(bufnr), "neoplane://workflow/")
			end)
			vim.api.nvim_buf_delete(buf, { force = true })
		end
		expect(function() return not active() end)
		assert(not pcall(output))
		assert(vim.deep_equal(statuses, { "killed" }), vim.inspect(statuses))
		assert(git(worktree, "diff", "--name-only", "--diff-filter=U") == "shared.txt")
		assert_target_preserved()
		if entry == "queue" then
			assert(queue.state(task).state == "skipped" and notices[1][1]:find("was killed", 1, true))
		else
			assert(#notices == 0, vim.inspect(notices))
		end
	]],
		{ entry, how }
	)
end)

each("a task that changes nothing records the target commit and is cleaned up", {
	{ "no commit" },
	{ "resolved to the target" },
}, function(kind)
	child.lua(
		[[
		if ... == "no commit" then
			tip = commit(main, "other.txt", "target")
		else
			commit(worktree, "shared.txt", "task")
			tip = commit(main, "shared.txt", "target")
			agent_actions = { "theirs" }
		end
		mark()
		queue_tasks()
		assert(assert_merged() == tip)
		assert_removed()
		assert(#notices == 0, vim.inspect(notices))
	]],
		{ kind }
	)
end)

T["a merge skipped by a busy target can be approved again at the same HEAD"] = function()
	child.lua([[
		tip = git(main, "rev-parse", "HEAD")
		write(index .. ".lock")
		fail_through("queue")
		assert(notices[1][1]:find("Could not lock the index", 1, true) and vim.uv.fs_stat(index .. ".lock"))
		vim.uv.fs_unlink(index .. ".lock")
		mark()
		auto.check({ task })
		assert(assert_merged() == tip)
		assert_removed()
	]])
end

T["a task that moved since its approval is not merged"] = function()
	child.lua([[
		setup_conflicts()
		mark()
		local jobstart = vim.fn.jobstart
		vim.fn.jobstart = function(cmd, opts)
			vim.fn.jobstart = jobstart
			git(worktree, "commit", "-q", "--allow-empty", "-m", "unapproved")
			return jobstart(cmd, opts)
		end
		queue_tasks()
		expect(function() return (queue.state(task) or {}).state == "skipped" end)
		assert(notices[1][1]:find("moved while its rebase started, from " .. approved, 1, true), notices[1][1])
		assert(calls() == 0)
		assert_target_preserved()
	]])
end

T["no Git command can switch, commit or stage in the target while it is updated"] = function()
	child.lua([[
		setup_conflicts()
		git(main, "branch", "alternative")
		local evidence = root .. "/evidence"
		hook("reference-transaction",
			'[ "$1" = prepared ] && [ "$PWD" = "' .. main .. '" ] && [ -f .git/index.lock ] || exit 0',
			"export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath GIT_CONFIG_VALUE_0=/dev/null",
			"cat > /dev/null",
			"try() { if git \"$@\" 2>/dev/null; then echo \"$1 passed\"; else echo \"$1 refused\"; fi >> '" .. evidence .. "'; }",
			"try switch --quiet alternative",
			"try commit --quiet --allow-empty -m concurrent",
			"try update-ref refs/heads/main " .. base,
			"echo staged > new.txt; try add new.txt; rm new.txt")
		mark()
		queue_tasks()
		assert_one_commit()
		assert(vim.deep_equal(vim.fn.readfile(evidence), {
			"switch refused", "commit refused", "update-ref refused", "add refused",
		}), vim.inspect(vim.fn.readfile(evidence)))
	]])
end

each("a target that changed during the attempt needs a fresh one", {
	{ "move", "fresh attempt is required" },
	{ "switch", "fresh attempt is required" },
	{ "edit", "Worktree is dirty" },
	{ "add", "Worktree is dirty" },
}, function(action, message)
	child.lua(
		[[
		local action, message = ...
		setup_conflicts()
		git(main, "branch", "alternative")
		agent_actions = { action }
		fail_through("queue")
		assert(notices[1][1]:find(message, 1, true), notices[1][1])
		assert(git(main, "show", "HEAD:shared.txt") == "target" and vim.fn.readfile(main .. "/shared.txt")[1] == "target")
		if action == "move" then
			assert(git(main, "log", "-1", "--format=%s") == "Concurrent target commit")
			assert(git(main, "rev-parse", "HEAD^") == tip)
		else
			assert(git(main, "rev-parse", "refs/heads/main") == tip)
			assert(git(main, "symbolic-ref", "--short", "HEAD") == (action == "switch" and "alternative" or "main"))
		end
		local status = { edit = "M other.txt", add = "?? new.txt" }
		assert(git(main, "status", "--porcelain") == (status[action] or ""), git(main, "status", "--porcelain"))
		assert(git(worktree, "show", "HEAD:shared.txt"):find("^resolved"))
		local attempted = vim.fn.readfile(folder .. "/mergeable.txt")[1]
		assert(attempted == approved)
		git(main, "switch", "-q", "main")
		git(main, "reset", "-q", "--hard")
		git(main, "clean", "-qf")
		tip = git(main, "rev-parse", "HEAD")
		mark()
		auto.check({ task })
		assert_one_commit()
	]],
		{ action, message }
	)
end)

each("a target that cannot be updated gets its files and index back", {
	{ "edited", "Files changed in " },
	{ "refused", "Could not move main" },
}, function(kind, message)
	child.lua(
		[[
		local kind, message = ...
		write(main .. "/.gitattributes", "shared.txt filter=watched")
		git(main, "add", ".gitattributes")
		git(main, "commit", "-qm", "attributes")
		git(worktree, "merge", "-q", "main")
		setup_conflicts()
		if kind == "edited" then
			local smudge = script(root .. "/smudge", '[ "$PWD" != "' .. main .. '" ] || echo edited > .gitattributes', "cat")
			git(main, "config", "filter.watched.smudge", smudge)
		else
			hook("reference-transaction", '[ "$1" = prepared ] && [ "$PWD" = "' .. main .. '" ] || exit 0', "chmod 555 .git/refs/heads")
		end
		fail_through("queue")
		assert(kind == "refused" or git(main, "hash-object", index) == index_before)
		vim.uv.fs_chmod(main .. "/.git/refs/heads", 493)
		assert(notices[1][1]:find(message, 1, true), notices[1][1])
		assert(git(main, "rev-parse", "HEAD") == tip and vim.fn.readfile(main .. "/shared.txt")[1] == "target")
		assert(git(main, "status", "--porcelain") == (kind == "edited" and "M .gitattributes" or ""), git(main, "status", "--porcelain"))
		assert(not vim.uv.fs_stat(main .. "/partial.txt") and #vim.fn.glob(main .. "/.git/index.*", false, true) == 0)
	]],
		{ kind, message }
	)
end)

each("a file of the target that the task would overwrite is kept", {
	{ "ignored", "before the merge" },
	{ "ignored", "update-index" },
	{ "untracked", "update-index" },
	{ "untracked", "read-tree" },
	{ "ignored parent", "update-index" },
	{ "ignored child", "update-index" },
}, function(kind, moment)
	child.lua(
		[[
		local kind, moment = ...
		write(main .. "/.git/info/exclude", kind ~= "untracked" and "private*" or "")
		local added = kind == "ignored parent" and "private/file.txt" or "private"
		local kept = main .. (kind == "ignored child" and "/private/file.txt" or "/private")
		write(worktree .. "/" .. added, "task")
		git(worktree, "add", "-f", added)
		git(worktree, "commit", "-qm", "private")
		setup_conflicts()
		local created = 0
		local function create()
			created = created + 1
			write(kept, "precious")
		end
		if moment == "before the merge" then
			create()
		else
			local system = vim.system
			vim.system = function(cmd, ...)
				if created == 0 and vim.tbl_contains(cmd, moment) then
					create()
				end
				return system(cmd, ...)
			end
		end
		fail_through("queue")
		assert(created == 1 and vim.fn.readfile(kept)[1] == "precious", vim.inspect(notices))
		assert(notices[1][1]:find("overwrit", 1, true), notices[1][1])
		assert(git(main, "hash-object", index) == index_before and git(main, "rev-parse", "HEAD") == tip)
		assert(git(main, "symbolic-ref", "HEAD") == "refs/heads/main")
		assert(vim.fn.readfile(main .. "/shared.txt")[1] == "target" and not vim.uv.fs_stat(main .. "/partial.txt"))
		assert(git(main, "status", "--porcelain") == (kind == "untracked" and "?? private" or ""))
		assert(#vim.fn.glob(main .. "/.git/**/*.lock", false, true) == 0 and #vim.fn.glob(main .. "/.git/index.*", false, true) == 0)
		assert(git(worktree, "rev-parse", "HEAD^") == tip)
		vim.fn.delete(main .. "/private", "rf")
		mark()
		auto.check({ task })
		assert_one_commit()
		assert(vim.fn.readfile(main .. "/" .. added)[1] == "task")
	]],
		{ kind, moment }
	)
end)

T["a task can turn a tracked file into a directory and back"] = function()
	child.lua([[
		git(worktree, "rm", "-q", "shared.txt")
		commit(worktree, "shared.txt/file.txt", "task")
		mark()
		queue_tasks()
		expect(function() return #successes == 1 end)
		assert(vim.fn.readfile(main .. "/shared.txt/file.txt")[1] == "task" and git(main, "status", "--porcelain") == "")
		git(main, "worktree", "add", "-qb", branch, worktree, "main")
		vim.uv.fs_unlink(folder .. "/merged.txt")
		git(worktree, "rm", "-qr", "shared.txt")
		commit(worktree, "shared.txt", "file")
		mark()
		auto.check({ task })
		expect(function() return #successes == 2 end)
		assert(vim.fn.readfile(main .. "/shared.txt")[1] == "file" and git(main, "status", "--porcelain") == "")
	]])
end

each("an update of the target that stops partway is undone, but not what others wrote meanwhile", {
	{ "filter" },
	{ "concurrent edit" },
	{ "filter that also fails for the old file" },
	{ "read-only directory" },
	{ "filter that cannot compare either" },
}, function(kind)
	child.lua(
		[[
		local kind = ...
		add_submodule()
		git(main, "config", "submodule.recurse", "true")
		write(main .. "/.gitattributes", "z.txt filter=checked", "shared.txt filter=compared")
		write(main .. "/a/old.txt", "old")
		write(main .. "/dir/x.txt", "x")
		write(main .. "/file", "file")
		write(main .. "/removed.txt", "removed")
		write(main .. "/z.txt", "z")
		git(main, "add", "-A")
		git(main, "commit", "-qm", "files")
		git(worktree, "merge", "-q", "main")
		git(worktree, "rm", "-qr", "removed.txt", "dir", "file")
		write(worktree .. "/a/new/added.txt", "added")
		write(worktree .. "/dir", "now a file")
		write(worktree .. "/file/y.txt", "now a directory")
		write(worktree .. "/shared.txt", "task")
		write(worktree .. "/other.txt", "task")
		write(worktree .. "/z.txt", kind == "read-only directory" and "z" or "zz")
		if kind == "read-only directory" then
			write(worktree .. "/a/old.txt", "task")
		end
		git(worktree, "add", "-A")
		git(worktree, "update-index", "--cacheinfo", "160000," .. string.rep("1", 40) .. ",lib")
		git(worktree, "commit", "-qm", "task")
		local broken = root .. "/broken"
		local before = kind == "filter that also fails for the old file" and "exit 1" or "grep -qx z || exit 1; echo z; exit 0"
		if kind == "concurrent edit" then
			before = "echo edited > '" .. main .. "/other.txt'; echo edited > '" .. main .. "/a/new/added.txt'; " .. before
		end
		if kind == "filter that cannot compare either" then
			before = "touch '" .. broken .. "'; exit 1"
		end
		git(main, "config", "filter.checked.smudge", script(root .. "/smudge", '[ "$PWD" != "' .. main .. '" ] || { ' .. before .. "; }", "cat"))
		git(main, "config", "filter.checked.clean", "cat")
		git(main, "config", "filter.compared.smudge", "cat")
		git(main, "config", "filter.compared.clean", script(root .. "/clean", "[ ! -f '" .. broken .. "' ] || exit 1", "cat"))
		git(main, "config", "filter.compared.required", "true")
		git(main, "config", "filter.checked.required", "true")
		if kind == "read-only directory" then
			vim.uv.fs_chmod(main .. "/a", 365)
		end
		tip = git(main, "rev-parse", "HEAD")
		index_before = git(main, "hash-object", index)
		fail_through("queue")
		vim.uv.fs_chmod(main .. "/a", 493)
		vim.uv.fs_unlink(broken)
		local unverified = kind == "filter that cannot compare either"
		local states = {
			["concurrent edit"] = "M other.txt\n?? a/new/",
			["filter that also fails for the old file"] = "D z.txt",
			["filter that cannot compare either"] = table.concat({
				"D dir/x.txt", " D file", " M other.txt", " M shared.txt", " D z.txt", "?? a/new/", "?? dir",
			}, "\n"),
		}
		assert(notices[1][1]:find("git read-tree", 1, true), notices[1][1])
		assert(git(main, "hash-object", index) == index_before and git(main, "rev-parse", "HEAD") == tip)
		assert(git(main, "status", "--porcelain") == (states[kind] or ""), git(main, "status", "--porcelain"))
		assert(vim.fn.readfile(main .. "/shared.txt")[1] == (unverified and "task" or "base"))
		assert(vim.fn.readfile(main .. "/removed.txt")[1] == "removed")
		if unverified then
			local named = vim.split(notices[1][1]:match("Could not put back.-\n(.*)"), "\n")
			for _, path in ipairs({ "a/new/added.txt", "dir", "dir/x.txt", "file", "file/y.txt", "other.txt", "shared.txt", "z.txt" }) do
				assert(vim.tbl_contains(named, path), path .. " is not in " .. notices[1][1])
			end
			assert(not vim.tbl_contains(named, "removed.txt"), notices[1][1])
		elseif kind == "concurrent edit" then
			assert(vim.fn.readfile(main .. "/other.txt")[1] == "edited" and vim.fn.readfile(main .. "/a/new/added.txt")[1] == "edited")
			assert(notices[1][1]:find("other.txt", 1, true) and notices[1][1]:find("a/new/added.txt", 1, true), notices[1][1])
		else
			assert(not vim.uv.fs_stat(main .. "/a/new"))
		end
		assert((notices[1][1]:find("Could not put back", 1, true) ~= nil) == (states[kind] ~= nil), notices[1][1])
		assert(#vim.fn.glob(main .. "/.git/index.*", false, true) == 0)
	]],
		{ kind }
	)
end)

each("quitting Neovim keeps the auto lock until the update of the target is recorded", {
	{ "lock registered first" },
	{ "wait registered first" },
}, function(order)
	child.lua(
		[[
		vim.api.nvim_create_autocmd("VimLeavePre", { callback = function() write(root .. "/leaving", "") end })
		if ... == "wait registered first" then
			require("neoplane.terms.artifacts.rebase_workflow")
		end
		write(main .. "/.gitattributes", "z.txt filter=slow")
		git(main, "add", ".gitattributes")
		git(main, "commit", "-qm", "attributes")
		git(worktree, "merge", "-q", "main")
		git(main, "config", "filter.slow.smudge", script(root .. "/smudge",
			'[ "$PWD" != "' .. main .. '" ] || { touch "' .. root .. '/updating"; for i in $(seq 1000); do [ ! -f "' .. root .. '/go" ] || break; sleep 0.01; done; }',
			"cat"))
		git(main, "config", "filter.slow.clean", "cat")
		commit(worktree, "shared.txt", "task")
		commit(worktree, "z.txt", "z")
		mark()
		queue_tasks()
		expect(function() return vim.uv.fs_stat(root .. "/updating") ~= nil end)
	]],
		{ order }
	)
	other.restart({ "-u", "NONE" })
	other.lua(
		[[
		vim.opt.rtp:prepend(vim.fn.getcwd())
		local root = ...
		vim.env.XDG_STATE_HOME = root .. "/state"
		require("neoplane").setup({ dirs = { projects = root .. "/projects", artifacts = root .. "/artifacts" }, steps = {} })
		require("neoplane.terms.artifacts.tasks").get = function() return {} end
		auto = require("neoplane.terms.artifacts.auto")
		vim.ui.select = function(_, _, done) done("merge") end
		auto.auto_trigger_next()
	]],
		{ root }
	)
	local lock = other.lua_get([[vim.fn.stdpath("state") .. "/neoterm-auto.lock"]])
	local other_pid = other.fn.getpid()
	local function other_leads()
		other.lua("auto.check({})")
		local present, lines = pcall(vim.fn.readfile, lock)
		return present and lines[1] == tostring(other_pid)
	end
	local main, merged = unpack(child.lua_get([[{ main, folder .. "/merged.txt" }]]))
	assert.same({ tostring(child.fn.getpid()) }, vim.fn.readfile(lock))
	child.api_notify.nvim_command("qall!")
	local loop_waker = assert(vim.uv.new_timer())
	loop_waker:start(0, 10, function() end)
	local left = vim.wait(3000, function()
		return vim.uv.fs_stat(root .. "/leaving") ~= nil
	end, 10)
	local taken = vim.wait(300, other_leads, 10)
	vim.fn.writefile({}, root .. "/go")
	local handed_over = vim.wait(5000, other_leads, 10)
	loop_waker:close()
	local recorded = vim.fn.filereadable(merged) == 1 and vim.fn.readfile(merged)[1]
	local function exits(neovim)
		return vim.fn.jobwait({ neovim.job.id }, 5000)[1] ~= -1
	end
	local exited = exits(child)
	local function git(...)
		return vim.trim(vim.fn.system({ "git", "-C", main, ... }))
	end
	local result, status = git("rev-parse", "main"), git("status", "--porcelain")
	local locks = vim.fn.glob(main .. "/.git/index.*", false, true)
	assert.same({ true, false, true, true }, { left, taken, handed_over, exited })
	assert.same(result, recorded)
	assert.same({ "", {} }, { status, locks })
	other.api_notify.nvim_command("qall!")
	assert(exits(other) and not vim.uv.fs_stat(lock))
end)

each("a task that only moves a submodule is merged, and leaves the checkout of the target submodule", {
	{ "diff.ignoreSubmodules", "all" },
	{ "diff.ignoreSubmodules", "none" },
	{ "submodule.recurse", "true" },
}, function(key, value)
	child.lua(
		[[
		local key, value = ...
		local one, two = add_submodule()
		git(worktree, "update-index", "--cacheinfo", "160000," .. two .. ",lib")
		git(worktree, "commit", "-qm", "bump")
		git(main, "config", key, value)
		mark()
		queue_tasks()
		expect(function() return #successes == 1 end)
		assert(git(main, "rev-parse", "HEAD:lib") == two and git(main, "rev-parse", "HEAD^") == tip)
		assert(vim.fn.readfile(folder .. "/merged.txt")[1] == git(main, "rev-parse", "HEAD"))
		assert(git(main .. "/lib", "rev-parse", "HEAD") == one and #notices == 0, vim.inspect(notices))
		assert(git(main, "status", "--porcelain") == (value == "all" and "" or "M lib"))
	]],
		{ key, value }
	)
end)

each("a worktree with submodules is removed only when nothing in them would be lost", {
	{ "nothing of its own" },
	{ "fetched tag outside the remote branches" },
	{ "submodule that the task removes" },
	{ "unpushed commit", "commits that no remote branch has" },
	{ "unpushed commit that a tag also has", "commits that no remote branch has" },
	{ "commit in a submodule no longer checked out", "commits that no remote branch has" },
	{ "change that the configuration hides", "Worktree is dirty" },
}, function(kind, message)
	child.lua(
		[[
		local kind, message = ...
		add_submodule()
		if kind:find("fetched tag") then
			git(root .. "/lib", "switch", "-q", "--detach")
			commit(root .. "/lib", "release.txt", "release")
			git(root .. "/lib", "tag", "release/v1")
			git(root .. "/lib", "switch", "-q", "main")
		end
		git(worktree, "submodule", "--quiet", "update", "--init")
		local lib = worktree .. "/lib"
		local modules = git_dir .. "/modules/lib"
		local own
		if message and kind:find("commit") then
			git(lib, "config", "user.name", "Test")
			git(lib, "config", "user.email", "test@example.com")
			own = commit(lib, "lib.txt", "own")
		end
		if kind:find("removes") then
			git(worktree, "rm", "-q", "lib")
		elseif kind:find("tag also") then
			git(lib, "tag", "own")
		elseif kind:find("fetched tag") then
			git(lib, "rev-parse", "--verify", "refs/tags/release/v1")
		end
		if kind:find("unpushed") then
			git(worktree, "add", "lib")
		elseif own then
			git(worktree, "submodule", "--quiet", "deinit", "-f", "lib")
		elseif message then
			git(main, "config", "diff.ignoreSubmodules", "all")
			write(lib .. "/new.txt", "own")
		end
		commit(worktree, "shared.txt", "task")
		mark()
		queue_tasks()
		expect(function() return #successes == 1 end)
		vim.wait(50)
		if not message then
			assert(#notices == 0, vim.inspect(notices))
			return assert_removed()
		end
		assert(#notices == 1 and notices[1][2] == vim.log.levels.WARN, vim.inspect(notices))
		assert(notices[1][1]:find("Could not remove the task worktree: ", 1, true) and notices[1][1]:find(message, 1, true), notices[1][1])
		assert(git(main, "branch", "--list", branch) ~= "")
		if own then
			assert(git(main, "--git-dir=" .. modules, "cat-file", "-t", own) == "commit")
		else
			assert(vim.fn.readfile(lib .. "/new.txt")[1] == "own")
		end
	]],
		{ kind, message }
	)
end)

T["no other merge starts once Neovim exits"] = function()
	child.lua([[
		local paths = require("neoplane.terms.artifacts.paths")
		local other = { path = artifacts .. "/example/scope/feat other/task.md", project = "example" }
		other.cwd, other.parts = vim.fs.dirname(other.path), { "example", "scope", "feat other" }
		write(other.path, "Another task.")
		write(main .. "/.gitattributes", "z.txt filter=slow")
		git(main, "add", ".gitattributes")
		git(main, "commit", "-qm", "attributes")
		tip = git(main, "rev-parse", "HEAD")
		git(worktree, "merge", "-q", "main")
		git(main, "config", "filter.slow.smudge", script(root .. "/smudge",
			'[ "$PWD" != "' .. main .. '" ] || { touch "' .. root .. '/updating"; for i in $(seq 500); do [ ! -f "' .. root .. '/leaving" ] || break; sleep 0.01; done; exit 1; }',
			"cat"))
		git(main, "config", "filter.slow.clean", "cat")
		git(main, "config", "filter.slow.required", "true")
		commit(worktree, "z.txt", "z")
		mark()
		vim.uv.fs_utime(folder .. "/mergeable.txt", 1000, 1000)
		local other_branch = paths.source(other.path).branch
		other_worktree = paths.checkout("example", other_branch)
		git(main, "worktree", "add", "-qb", other_branch, other_worktree, "main")
		other_approved = commit(other_worktree, "two.txt", "two")
		write(other.cwd .. "/mergeable.txt", other_approved)
		require("neoplane.terms.artifacts.tasks").get = function() return { task, other } end
		vim.api.nvim_create_autocmd("VimLeavePre", {
			callback = function()
				write(root .. "/leaving", "")
				vim.wait(5000, function() return (queue.state(task) or {}).state == "skipped" end, 5)
				vim.wait(500)
				write(root .. "/states", queue.state(task).state, (queue.state(other) or { state = "merged" }).state)
			end,
		})
		queue_tasks()
		expect(function() return vim.uv.fs_stat(root .. "/updating") ~= nil end)
	]])
	local main, tip, other, approved = unpack(child.lua_get("{ main, tip, other_worktree, other_approved }"))
	child.api_notify.nvim_command("qall!")
	assert(vim.fn.jobwait({ child.job.id }, 10000)[1] ~= -1)
	local function head(cwd)
		return vim.trim(vim.fn.system({ "git", "-C", cwd, "rev-parse", "HEAD" }))
	end
	assert.same({ "skipped", "waiting" }, vim.fn.readfile(root .. "/states"))
	assert.same({ tip, approved }, { head(main), head(other) })
end

T["a resolution that Git recorded before still goes through the agent"] = function()
	child.lua([[
		git(main, "config", "rerere.enabled", "true")
		git(main, "config", "rerere.autoupdate", "true")
		approved = commit(worktree, "shared.txt", "task")
		tip = commit(main, "shared.txt", "target")
		vim.system({ "git", "-C", worktree, "rebase", "main" }):wait()
		write(worktree .. "/shared.txt", "recorded")
		git(worktree, "add", "shared.txt")
		vim.system({ "git", "-C", worktree, "rebase", "--continue" }, { env = { GIT_EDITOR = "true" } }):wait()
		git(worktree, "reset", "-q", "--hard", approved)
		mark()
		queue_tasks()
		assert_one_commit()
		assert(calls() == 1 and git(main, "show", "HEAD:shared.txt"):find("^resolved"))
	]])
end

T["a target file touched without a change does not prevent the merge"] = function()
	child.lua([[
		setup_conflicts()
		agent_actions = { "touch" }
		mark()
		queue_tasks()
		assert_one_commit()
	]])
end

T["files that the task stops ignoring do not prevent its merge"] = function()
	child.lua([[
		commit(main, ".gitignore", "built.txt")
		git(worktree, "merge", "-q", "main")
		write(main .. "/built.txt", "built")
		commit(worktree, ".gitignore", "")
		mark()
		queue_tasks()
		expect(function() return #successes == 1 end)
		assert(git(main, "status", "--porcelain") == "?? built.txt")
	]])
end

T["a rejected commit leaves its changes staged in the task worktree, to finish and approve again"] = function()
	child.lua([[
		setup_conflicts()
		hook("pre-commit", 'pwd >> "' .. root .. '/hook-cwd"', "echo rejected by hook >&2", "exit 1")
		fail_through("queue")
		assert(vim.fn.readfile(root .. "/hook-cwd")[1] == worktree)
		assert(output():find("rejected by hook", 1, true) and notices[1][1]:find("The commit failed (exit code 1)", 1, true))
		assert(git(worktree, "symbolic-ref", "--short", "HEAD") == branch and git(worktree, "rev-parse", "HEAD") == tip)
		assert(git(worktree, "diff", "--cached", "--name-only") == "other.txt\npartial.txt\nshared.txt")
		assert(git(worktree, "rev-parse", "ORIG_HEAD") == approved)
		assert_target_preserved()
		hook("pre-commit", "exit 0")
		git(worktree, "commit", "-qm", "finished by hand")
		auto.check({ task })
		assert(queue.state(task).state == "skipped")
		mark()
		auto.check({ task })
		assert_one_commit()
		assert_removed()
	]])
end

T["a merge that cannot be recorded says so and cleans nothing up"] = function()
	child.lua([[
		setup_conflicts()
		assert(vim.uv.fs_symlink(folder .. "/missing/merged.txt", folder .. "/merged.txt"))
		mark()
		queue_tasks()
		expect(function() return #notices == 1 and not active() end)
		local result = git(main, "rev-parse", "HEAD")
		assert(git(main, "rev-parse", "HEAD^") == tip and #successes == 0)
		assert(notices[1][1]:find("main has the task at " .. result .. ", but " .. folder .. "/merged.txt could not be written", 1, true), notices[1][1])
		assert(vim.uv.fs_stat(worktree))
	]])
end

each("a cleanup failure after the merge is a warning, not a failed merge", {
	{ "worktree", "Could not remove the task worktree: git worktree remove" },
	{ "read-only directory", "Could not remove the task worktree: git worktree remove" },
	{ "remote", "Could not remove the remote task branch: git ls-remote" },
}, function(kind, message)
	child.lua(
		[[
		local kind, message = ...
		setup_conflicts()
		if kind == "worktree" then
			git(main, "worktree", "lock", worktree)
		elseif kind == "read-only directory" then
			write(main .. "/.git/info/exclude", "out/")
			write(worktree .. "/out/file", "ignored")
			vim.uv.fs_chmod(worktree .. "/out", 365)
		else
			git(main, "remote", "add", "origin", "ssh://remote.invalid/repository")
			git(main, "config", "core.sshCommand", script(root .. "/ssh",
				'echo "$GIT_TERMINAL_PROMPT,$GIT_ASKPASS,$SSH_ASKPASS_REQUIRE" > "' .. root .. '/unattended"', "exit 1"))
		end
		mark()
		queue_tasks()
		assert_one_commit()
		vim.wait(100)
		vim.uv.fs_chmod(worktree .. "/out", 493)
		assert(#successes == 1 and #notices == 1 and notices[1][2] == vim.log.levels.WARN, vim.inspect(notices))
		assert(notices[1][1]:find("is merged, but its cleanup failed", 1, true) and notices[1][1]:find(message, 1, true), notices[1][1])
		assert(output("merge:"):find(message, 1, true))
		assert((vim.uv.fs_stat(worktree) ~= nil) == (kind ~= "remote"))
		assert((git(main, "branch", "--list", branch) ~= "") == (kind ~= "remote"))
		if kind == "remote" then
			assert(vim.deep_equal(vim.fn.readfile(root .. "/unattended"), { "0,,never" }))
		end
		auto.check({ task })
		assert(queue.state(task) == nil)
	]],
		{ kind, message }
	)
end)

each("only the remote branch named as the task is deleted, unless it has commits the task never had", {
	{ "rewritten", false },
	{ "advanced", true },
	{ "target", false, "destination" },
	{ "target advanced", true, "destination" },
	{ "stacked", false, "stacked" },
	{ "rebased onto a newer push", false, "stacked" },
	{ "renamed", false, "me/renamed" },
	{ "tracked by the target", true },
}, function(kind, kept, upstream)
	child.lua(
		[[
		local kind, kept, upstream = ...
		if upstream == "stacked" then
			git(main, "worktree", "remove", worktree)
			git(main, "branch", "-qm", branch, "stacked")
			git(main, "worktree", "add", "-q", worktree, "stacked")
			commit(worktree, "feature.txt", "not merged")
			git(worktree, "switch", "-qc", branch)
		end
		setup_conflicts()
		remote_repo()
		local function advance(name)
			local other = root .. "/other"
			git(root, "clone", "-qb", name, remote, other)
			git(other, "config", "user.name", "Other")
			git(other, "config", "user.email", "other@example.com")
			commit(other, "theirs.txt", "theirs")
			git(other, "push", "-q")
		end
		if upstream then
			local source = { destination = "main", stacked = "stacked", ["me/renamed"] = branch }
			git(main, "push", "-q", "origin", source[upstream] .. ":refs/heads/" .. upstream)
			if upstream == "destination" then
				git(main, "branch", "-qu", "origin/destination", "main")
			end
		end
		if kind == "rebased onto a newer push" then
			advance(upstream)
			git(worktree, "fetch", "-q", "origin")
			git(worktree, "rebase", "-q", "origin/" .. upstream)
		end
		git(worktree, "push", "-q", "origin", branch)
		git(main, "config", "branch." .. branch .. ".remote", "origin")
		git(main, "config", "branch." .. branch .. ".merge", "refs/heads/" .. (upstream or branch))
		local shared = kind == "tracked by the target"
		if kind == "rewritten" then
			git(worktree, "commit", "-q", "--amend", "-m", "reworded")
		elseif shared then
			git(main, "branch", "-qu", "origin/" .. branch, "main")
		elseif kept then
			advance(branch)
		end
		local own = remote_branch(branch)
		local tracked = upstream and remote_branch(upstream)
		assert(own ~= "" and tracked ~= "")
		mark()
		queue_tasks()
		assert_one_commit()
		assert_removed()
		assert(remote_branch(branch) == (kept and own or ""), "the branch named as the task")
		local log = table.concat(successes[1].output, "\n")
		if upstream then
			assert(remote_branch(upstream) == tracked, "the upstream")
		end
		local kept_notices = vim.tbl_filter(function(message) return message:find("Kept", 1, true) ~= nil end, infos)
		local message = upstream and "Kept origin refs/heads/" .. upstream .. ", which is not named as the task branch"
			or shared and "Kept origin refs/heads/" .. branch .. ", the remote branch of the merge target"
		assert(vim.deep_equal(kept_notices, { message or nil }), vim.inspect(infos))
		assert(not message or log:find(message, 1, true), log)
		if kept and not shared then
			assert(#notices == 1 and notices[1][1]:find("has commits that the task does not", 1, true))
		else
			assert(#notices == 0, vim.inspect(notices))
		end
	]],
		{ kind, kept, upstream }
	)
end)

return T
