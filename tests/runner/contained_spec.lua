local MiniTest = require("mini.test")

local repo = vim.uv.cwd()
local supported = vim.system({
	"sh",
	"-c",
	"unshare --user --map-current-user --pid --fork --kill-child true",
})
	:wait().code == 0
local one_worker, two_workers = "1", "2"

local root, bin, running

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			running = {}
			root = assert(vim.uv.fs_mkdtemp((vim.env.TMPDIR or "/tmp") .. "/nr.XXXXXX"))
			bin = root .. "/.tests/bin"
			for _, dir in ipairs({ "scripts", "tests/runner", ".tests/bin" }) do
				vim.fn.mkdir(root .. "/" .. dir, "p")
			end
			for _, file in ipairs({
				"scripts/test",
				"tests/minit.lua",
				"tests/runner/contained.lua",
				"tests/runner/mini_test.lua",
				"tests/runner/process.lua",
			}) do
				assert(vim.uv.fs_copyfile(repo .. "/" .. file, root .. "/" .. file))
			end
			assert(vim.uv.fs_symlink(repo .. "/.tests/mini.test", root .. "/.tests/mini.test"))
			assert(vim.system({ "git", "init", "-q", root }):wait().code == 0)
		end,
		post_case = function()
			for _, process in ipairs(running) do
				if not process:is_closing() then
					process:kill("sigterm")
				end
				process:wait(15000)
			end
			vim.fs.rm(root, { recursive = true })
		end,
	},
})

local function contained_case(name, case, parameters)
	T[name] = MiniTest.new_set({
		parametrize = parameters,
		hooks = {
			pre_case = function()
				if not supported then
					MiniTest.skip("contained workers are not supported on this host")
				end
			end,
		},
	})
	T[name]["with"] = case
end

local function write(path, content)
	vim.fn.mkdir(vim.fs.dirname(root .. "/" .. path), "p")
	vim.fn.writefile(vim.split(content, "\n"), root .. "/" .. path)
end

local function read(path)
	return table.concat(vim.fn.readfile(root .. "/" .. path), "\n")
end

local function spec(name, body)
	local path = "tests/" .. name .. "_spec.lua"
	write(path, 'local T = MiniTest.new_set()\nT["case"] = function()\n' .. body .. "\nend\nreturn T")
	return path
end

local function shim(name, body)
	write(".tests/bin/" .. name, "#!/bin/sh\n" .. body)
	assert(vim.uv.fs_chmod(bin .. "/" .. name, 448))
end

local function path_without_unshare()
	for _, name in ipairs({ "bash", "env", "git", "mkdir", "nvim", "sh", "true" }) do
		assert(vim.uv.fs_symlink(vim.fn.exepath(name), bin .. "/" .. name))
	end
	return bin
end

local function start(workers, specs, env)
	local process = vim.system(vim.list_extend({ root .. "/scripts/test" }, specs), {
		cwd = root,
		text = true,
		env = vim.tbl_extend(
			"force",
			{ NEOPLANE_TEST_WORKERS = workers, PATH = bin .. ":" .. vim.env.PATH },
			env or {}
		),
	})
	table.insert(running, process)
	return process
end

local function finish(process)
	local result = process:wait(20000)
	return result.code, result.stdout .. result.stderr
end

local function run(...)
	return finish(start(...))
end

local function wait_for(path, size)
	for _ = 1, 1000 do
		local stat = vim.uv.fs_stat(root .. "/" .. path)
		if stat and stat.size >= (size or 1) then
			return
		end
		vim.uv.sleep(10)
	end
	error(path .. " was not written")
end

local function set_worker_timeout(milliseconds)
	local source, replaced =
		read("tests/runner/contained.lua"):gsub("(worker_timeout_ms =)[^\n]*", "%1 " .. milliseconds, 1)
	assert(replaced == 1)
	write("tests/runner/contained.lua", source)
end

local function includes(text, expected)
	assert(text:find(expected, 1, true), ("%q is not in:\n%s"):format(expected, text))
end

local function occurrences(text, expected)
	return select(2, text:gsub(vim.pesc(expected), ""))
end

local function logs(suffix)
	return vim.fn.glob(root .. "/.tests/runs/*/*" .. suffix, false, true)
end

--- Returns code that waits for a condition. Inside a MiniTest case, `vim.wait` only checks its condition when another
--- event wakes the loop, so it can notice a new file seconds late.
---@param condition string
---@return string
local function wait_until(condition)
	return ([[
	do
		local remaining = 1500
		while not (%s) do
			remaining = remaining - 1
			assert(remaining > 0, "waited too long")
			vim.uv.sleep(10)
		end
	end
]]):format(condition)
end

--- Returns code that appends a line to a file.
---@param path string
---@param line string
---@return string
local function append_line(path, line)
	return ([[
	do
		local file = assert(io.open(%q, "a"))
		file:write(%q, "\n")
		file:close()
	end
]]):format(path, line)
end

--- Leaves a dead process in the process group of a worker for up to half a second after the worker is killed.
---@param spec_name string
local function shim_lingering_group(spec_name)
	shim(
		"unshare",
		([[
case "$*" in
*%s*) (sleep 100 & exec setsid tail --pid=$$ -s 0.5 -f /dev/null) >/dev/null 2>&1 & ;;
esac
exec '%s' "$@"]]):format(spec_name, vim.fn.exepath("unshare"))
	)
end

local function start_descendants(name)
	return ([[
	vim.fn.mkdir("<name>")
	vim.fn.writefile({ vim.uv.fs_readlink("/proc/self") }, "<name>/worker")
	local script = "trap '' TERM HUP; read pid rest < /proc/self/stat; echo $pid > <name>/%s; while :; do sleep 0.1; done"
	vim.fn.jobstart({ "sh", "-c", script:format("terminal") }, { term = true })
	vim.system({ "setsid", "sh", "-c", "(" .. script:format("session") .. ") & exit" })
	vim.uv.spawn("sh", { args = { "-c", script:format("holder") }, stdio = { nil, 1, 2 } }, function() end)
	local function started(name)
		local stat = vim.uv.fs_stat("<name>/" .. name)
		return stat ~= nil and stat.size > 0
	end
]] .. wait_until('started("terminal") and started("session") and started("holder")') .. [[
	vim.fn.writefile({ "ready" }, "<name>/ready")
]]):gsub("<name>", name) .. "\n"
end

local function descendants(name)
	return vim.iter({ "worker", "terminal", "session", "holder" })
		:filter(function(process)
			return vim.uv.fs_stat("/proc/" .. vim.trim(read(name .. "/" .. process))) ~= nil
		end)
		:totable()
end

contained_case("each spec has its own Neovim, PID namespace and logs", function()
	local body = [[
		vim.fn.writefile({ vim.uv.fs_readlink("/proc/self/ns/pid"), vim.uv.getuid() }, "%s")
		assert(vim.env.NEOPLANE_TEST_WORKERS == nil and vim.env.XDG_RUNTIME_DIR == nil)
		local child = MiniTest.new_child_neovim()
		child.start({ "-u", "NONE" })
		child.lua('vim.fn.jobstart({ "sh", "-c", "test -t 1 && echo on a terminal; sleep 5" }, { term = true })')
		assert(vim.wait(5000, function() return child.api.nvim_buf_get_lines(0, 0, 1, false)[1] == "on a terminal" end, 10))
		child.stop()
		print("printed by %s")
	]]
	local first, second = spec("first", body:format("first", "first")), spec("second", body:format("second", "second"))
	local code, output = run(one_worker, { first, second })
	assert(code == 0, output)
	includes(output, "2 spec files passed, 0 failed")
	local first_seen, second_seen = vim.fn.readfile(root .. "/first"), vim.fn.readfile(root .. "/second")
	assert(first_seen[1] ~= second_seen[1] and first_seen[1] ~= vim.uv.fs_readlink("/proc/self/ns/pid"))
	assert(first_seen[2] == tostring(vim.uv.getuid()))
	assert.same(2, #logs(".nvim.log"))
	local captured = vim.iter(logs(".output.log"))
		:map(function(path)
			return table.concat(vim.fn.readfile(path), "\n")
		end)
		:totable()
	assert.same(2, #captured)
	assert(captured[1]:find("printed by first", 1, true) and not captured[1]:find("printed by second", 1, true))
	assert(captured[2]:find("printed by second", 1, true) and not captured[2]:find("printed by first", 1, true))
end)

contained_case("file permissions apply to the worker", function()
	local path = spec(
		"permissions",
		[[
		vim.fn.mkdir("locked")
		vim.uv.fs_chmod("locked", 365)
		assert(vim.uv.fs_open("locked/file", "w", 420) == nil)
	]]
	)
	local code, output = run(one_worker, { path, spec("other", "") })
	assert(code == 0 or vim.uv.getuid() == 0, output)
end)

contained_case("no descendant survives", function(ending, outcome)
	set_worker_timeout(ending == "print" and 3000 or 15000)
	local endings = {
		succeed = "",
		fail = 'error("deliberate failure")',
		die = 'vim.uv.kill(vim.uv.os_getpid(), "sigkill") vim.wait(20000)',
		print = 'for _ = 1, 200 do io.stdout:write("still running\\n") io.stdout:flush() vim.uv.sleep(50) end',
	}
	local ending_spec = spec("ending", start_descendants("ending") .. endings[ending])
	local other = spec("other", 'vim.fn.writefile({ "ran" }, "other")')
	local code, output = run(one_worker, { ending_spec, other })
	assert.same({}, descendants("ending"))
	assert.same("ran", read("other"))
	if outcome then
		assert.same(1, code)
		assert.same(1, occurrences(output, "tests/ending_spec.lua " .. outcome))
		assert.same(1, occurrences(output, "Output: "))
		includes(output, "1 spec files passed, 1 failed")
	else
		assert(code == 0, output)
	end
	if ending == "fail" then
		includes(output, "deliberate failure")
	end
end, {
	{ "succeed" },
	{ "fail", "failed with exit code 1" },
	{ "die", "killed by signal 9" },
	{ "print", "timed out after 3 s" },
})

contained_case("an interruption ends only its own run and starts nothing more", function(signal)
	shim_lingering_group("a_active_spec.lua")
	local interrupted = start(two_workers, {
		spec("a_active", start_descendants("a_active") .. "vim.wait(20000)"),
		spec("b_active", start_descendants("b_active") .. "vim.wait(20000)"),
		spec("c_queued", 'vim.fn.writefile({ "ran" }, "queued")'),
	})
	local overlapping = start(two_workers, {
		spec("d_overlapping", start_descendants("d_overlapping") .. wait_until('vim.uv.fs_stat("go")')),
		spec("e_overlapping", start_descendants("e_overlapping") .. wait_until('vim.uv.fs_stat("go")')),
	})
	for _, name in ipairs({ "a_active", "b_active", "d_overlapping", "e_overlapping" }) do
		wait_for(name .. "/ready")
	end
	interrupted:kill(signal)
	interrupted:kill(signal)
	local code, output = finish(interrupted)
	assert(code ~= 0 and code ~= 124, output)
	for _, name in ipairs({ "a_active", "b_active" }) do
		assert.same({}, descendants(name))
		assert.same(1, occurrences(output, "tests/" .. name .. "_spec.lua was interrupted"))
	end
	assert.same(2, occurrences(output, "Output: "))
	includes(output, "0 spec files passed, 0 failed, 2 interrupted, 1 not started")
	assert(vim.uv.fs_stat(root .. "/queued") == nil)

	assert.same(4, #descendants("d_overlapping"))
	assert.same(4, #descendants("e_overlapping"))
	write("go", "")
	code, output = finish(overlapping)
	assert(code == 0, output)
	includes(output, "2 spec files passed, 0 failed. Logs: ")
	for _, name in ipairs({ "d_overlapping", "e_overlapping" }) do
		assert.same({}, descendants(name))
		assert.same(1, #logs(name .. "_spec.output.log"))
	end
end, { { "sigint" }, { "sigterm" }, { "sighup" } })

contained_case("the death of the launcher ends its worker", function()
	shim("unshare", ("[ $$ = 1 ] || echo $$ > launcher\nexec '%s' \"$@\""):format(vim.fn.exepath("unshare")))
	local orphan = spec("orphan", start_descendants("orphan") .. "vim.wait(20000)")
	local process = start(one_worker, { orphan, spec("other", "") })
	wait_for("orphan/ready")
	assert(vim.uv.kill(tonumber(read("launcher")), "sigkill") == 0)
	local code, output = finish(process)
	assert.same({}, descendants("orphan"))
	assert.same(1, code)
	includes(output, "tests/orphan_spec.lua killed by signal 9")
end)

contained_case("only failures and totals are printed, and other specs still run", function()
	set_worker_timeout(4000)
	shim(
		"unshare",
		([[
case "$*" in
*unlaunched_spec.lua*) echo "unshare: no more namespaces" >&2; exit 1 ;;
esac
exec '%s' "$@"]]):format(vim.fn.exepath("unshare"))
	)
	local hang = 'io.stdout:write("hanging\\n") io.stdout:flush() vim.wait(20000)'
	local code, output = run(two_workers, {
		spec("a_hanging", hang),
		spec("b_hanging", hang),
		spec("failing", 'print("before the failure") error("deliberate failure")'),
		spec("killed", 'vim.uv.kill(vim.uv.os_getpid(), "sigsegv") vim.wait(20000)'),
		spec("passing", 'print("printed by passing")'),
		spec("unlaunched", ""),
	})
	assert.same(1, code)
	local failures = {
		{ "001-a_hanging", "timed out after 4 s", "hanging" },
		{ "002-b_hanging", "timed out after 4 s", "hanging" },
		{ "003-failing", "failed with exit code 1", "deliberate failure" },
		{ "004-killed", "killed by signal 11" },
		{ "006-unlaunched", "could not be launched: unshare: no more namespaces" },
	}
	for _, failure in ipairs(failures) do
		local log, reason, printed = unpack(failure)
		includes(output, ("tests/%s_spec.lua %s\n"):format(log:sub(5), reason))
		assert(output:find("Output: [^\n]*/" .. vim.pesc(log) .. "_spec%.output%.log\nNeovim log: [^\n]*\n"), output)
		if printed then
			includes(output, printed)
			includes(table.concat(vim.fn.readfile(logs(log .. "_spec.output.log")[1]), "\n"), printed)
		end
	end
	assert.same(#failures, occurrences(output, "Output: "))
	assert.same(0, occurrences(output, "passing"))
	assert(output:find("\n1 spec files passed, 5 failed%. Logs: [^\n]*\n$"), output)
end)

contained_case("a launcher that cannot be started is reported for each spec", function()
	local path = path_without_unshare()
	shim("unshare", ("'%s' \"$0\"\nexec '%s' \"$@\""):format(vim.fn.exepath("unlink"), vim.fn.exepath("unshare")))
	local code, output = run(one_worker, { spec("first", ""), spec("second", "") }, { PATH = path })
	assert.same(1, code)
	for _, name in ipairs({ "first", "second" }) do
		assert(output:find("tests/" .. name .. "_spec%.lua could not be launched: [^\n]*ENOENT"), output)
	end
	includes(output, "0 spec files passed, 2 failed")
end)

T["one explicit spec runs directly whatever the number of workers"] = function()
	local path = spec("only", 'vim.fn.writefile({ vim.uv.fs_readlink("/proc/self/ns/pid") }, "only")')
	local code, output = run("many", { path })
	assert(code == 0, output)
	includes(output, "Total number of cases:")
	assert(vim.uv.fs_stat(root .. "/.tests/runs") == nil)
end

contained_case(
	"selected specs start in path order and fill free slots up to the limit",
	function(limit, workers, full_suite)
		local names = {}
		for index = 1, limit + 2 do
			names[index] = string.char(("a"):byte() + index - 1)
		end
		local body = append_line("events", "<name> started")
			.. wait_until('vim.uv.fs_stat("release-<name>")')
			.. append_line("events", "<name> completed")
		local specs = vim.iter(names)
			:rev()
			:map(function(name)
				return spec(name, (body:gsub("<name>", name)))
			end)
			:totable()
		local function wait_for_events(count)
			wait_for("events", count.started * #"a started\n" + count.completed * #"a completed\n")
		end

		local process = start(workers, full_suite and {} or specs)
		wait_for_events({ started = limit, completed = 0 })
		vim.uv.sleep(300)
		local events = vim.fn.readfile(root .. "/events")
		table.sort(events)
		local expected = vim.iter(names)
			:take(limit)
			:map(function(name)
				return name .. " started"
			end)
			:totable()
		assert.same(expected, events)

		for index = limit, limit + 1 do
			write("release-" .. names[index], "")
			wait_for_events({ started = index + 1, completed = index - limit + 1 })
			vim.list_extend(expected, { names[index] .. " completed", names[index + 1] .. " started" })
		end
		assert.same(vim.list_slice(expected, limit + 1), vim.list_slice(vim.fn.readfile(root .. "/events"), limit + 1))

		for _, name in ipairs(names) do
			write("release-" .. name, "")
		end
		local code, output = finish(process)
		assert(code == 0, output)
		includes(output, limit + 2 .. " spec files passed, 0 failed")
	end,
	{ { 1, "1" }, { 8, "8" }, { 4, "", false }, { 4, "", true } }
)

contained_case("measured slow specs start first, then unlisted paths in path order", function()
	local slowest = spec("neoplane/terms_end_starting", append_line("ran", "slowest"))
	local slower = spec("neoplane/terms/artifacts/auto_modes_dismissal", append_line("ran", "slower"))
	local first_unlisted = spec("a", append_line("ran", "a"))
	local last_unlisted = spec("z", append_line("ran", "z"))
	local code, output = run(one_worker, { last_unlisted, slower, "./" .. slowest, first_unlisted, slowest })
	assert(code == 0, output)
	includes(output, "5 spec files passed, 0 failed")
	assert.same({ "slowest", "slower", "slowest", "a", "z" }, vim.fn.readfile(root .. "/ran"))
end)

contained_case("arguments select specs", function(arguments, expected, missing)
	for _, name in ipairs({ "a", "b", "nested/c" }) do
		spec(name, append_line("ran", name))
	end
	local code, output = run(one_worker, arguments)
	assert.same(expected, vim.fn.readfile(root .. "/ran"))
	includes(output, ("%d spec files passed, %d failed"):format(#expected, missing and 1 or 0))
	if missing then
		assert.same(1, code)
		includes(output, missing .. " failed with exit code 1")
		includes(output, "cannot open " .. missing)
	else
		assert(code == 0, output)
	end
end, {
	{ {}, { "a", "b", "nested/c" } },
	{ { "tests" }, { "a", "b", "nested/c" } },
	{ { "tests/nested/c_spec.lua", "tests/a_spec.lua" }, { "a", "nested/c" } },
	{ { "tests", "tests/b_spec.lua", "README.md", "tests/a_spec.lua" }, { "a", "b" } },
	{ { "tests/b_spec.lua", "tests/a_spec.lua", "tests/b_spec.lua" }, { "a", "b" } },
	{ { "tests/a_spec.lua", "./tests/a_spec.lua" }, { "a", "a" } },
	{ { "tests/missing_spec.lua", "tests/a_spec.lua" }, { "a" }, "tests/missing_spec.lua" },
})

contained_case("overlapping runs of the same specs have their own logs and results", function()
	local body = append_line("arrived", "<name>")
		.. wait_until('#vim.fn.readfile("arrived") == 4')
		.. [[
		local child = MiniTest.new_child_neovim()
		child.start({ "-u", "NONE" })
		child.stop()
		assert(vim.env.OUTCOME ~= "fail", "deliberate failure")
	]]
	local specs = { spec("first", (body:gsub("<name>", "first"))), spec("second", (body:gsub("<name>", "second"))) }
	local failing = start(two_workers, specs, { OUTCOME = "fail" })
	local passing = start(two_workers, specs, { OUTCOME = "pass" })
	local failing_code, failing_output = finish(failing)
	local passing_code, passing_output = finish(passing)
	assert.same(1, failing_code)
	assert(passing_code == 0, passing_output)
	includes(failing_output, "0 spec files passed, 2 failed")
	includes(passing_output, "2 spec files passed, 0 failed")
	for _, case in ipairs({ { output = failing_output, failures = 1 }, { output = passing_output, failures = 0 } }) do
		local directory = case.output:match("Logs: ([^\n]+)")
		for _, name in ipairs({ "/001-first", "/002-second" }) do
			local output = table.concat(vim.fn.readfile(directory .. name .. "_spec.output.log"), "\n")
			assert.same(case.failures, math.min(1, occurrences(output, "deliberate failure")))
		end
	end
	assert.same(4, #logs(".output.log"))
end)

T["malformed numbers of workers are rejected"] =
	MiniTest.new_set({ parametrize = { { "0" }, { "9" }, { "2.5" }, { "many" } } })
T["malformed numbers of workers are rejected"]["with"] = function(workers)
	local code, output = run(workers, { spec("first", 'vim.fn.writefile({ "ran" }, "first")'), spec("second", "") })
	assert.same(1, code)
	includes(output, ('NEOPLANE_TEST_WORKERS must be a whole number from 1 to 8, not "%s"'):format(workers))
	assert(vim.uv.fs_stat(root .. "/first") == nil)
end

T["a host without namespaces runs directly unless several workers are requested"] = MiniTest.new_set({
	parametrize = { { "blocked", "Operation not permitted" }, { "missing", "`unshare` is not installed" } },
})
T["a host without namespaces runs directly unless several workers are requested"]["with"] = function(kind, reason)
	local path
	if kind == "blocked" then
		shim("unshare", 'echo "unshare: unshare failed: Operation not permitted" >&2; exit 1')
	else
		path = path_without_unshare()
	end
	local specs = { spec("first", 'vim.fn.writefile({ "ran" }, "first")'), spec("second", "") }
	local env = path and { PATH = path }
	local code, output = run(two_workers, specs, env)
	assert.same(1, code)
	includes(output, reason)
	includes(output, "Unset NEOPLANE_TEST_WORKERS")
	assert(vim.uv.fs_stat(root .. "/first") == nil)

	for workers, notices in pairs({ [""] = 1, [one_worker] = 1 }) do
		code, output = run(workers, specs, env)
		assert(code == 0, output)
		assert.same("ran", read("first"))
		assert.same(notices, occurrences(output, reason))
		includes(output, "Total number of cases:")
		vim.fs.rm(root .. "/first")
	end
end

local function shim_clone(body)
	assert(vim.uv.fs_unlink(root .. "/.tests/mini.test"))
	shim(
		"git",
		([[
[ "$1" = clone ] || exec '%s' "$@"
for destination; do :; done
echo clone >> clones
mkdir -p "$destination/lua/mini"
%s
cp -R '%s/.' "$destination"]]):format(vim.fn.exepath("git"), body, repo .. "/.tests/mini.test")
	)
end

local function staged_clones()
	return vim.fn.glob(root .. "/.tests/mini.test*", false, true)
end

local function cold_case(name, case)
	T[name] = MiniTest.new_set({ parametrize = { { "" }, { one_worker } } })
	T[name]["with"] = function(workers)
		if workers == one_worker and not supported then
			MiniTest.skip("contained workers are not supported on this host")
		end
		local specs = { spec("first", 'vim.fn.writefile({ "ran" }, "first")') }
		if workers == one_worker then
			table.insert(specs, spec("second", ""))
		end
		case(workers, specs)
	end
end

cold_case("a cold run clones once and a warm run reuses the clone", function(workers, specs)
	shim_clone("")
	for _ = 1, 2 do
		local code, output = run(workers, specs)
		assert(code == 0, output)
		includes(output, workers == one_worker and "2 spec files passed, 0 failed" or "Total number of cases:")
	end
	assert.same("clone", read("clones"))
	assert.same({ root .. "/.tests/mini.test" }, staged_clones())
end)

cold_case("a failed clone leaves nothing behind and runs no specs", function(workers, specs)
	shim_clone('echo "fatal: unreachable" >&2; exit 128')
	local code, output = run(workers, specs)
	assert.same(1, code)
	includes(output, "Could not clone mini.test")
	includes(output, "fatal: unreachable")
	assert.same({}, staged_clones())
	assert(vim.uv.fs_stat(root .. "/first") == nil)
end)

cold_case("an interrupted clone leaves nothing behind and runs no specs", function(workers, specs)
	shim_clone("trap '' TERM INT; echo $$ > cloning; while :; do sleep 0.1; done")
	local process = start(workers, specs)
	wait_for("cloning")
	process:kill("sigint")
	local code, output = finish(process)
	assert(code ~= 0 and code ~= 124, output)
	includes(output, "Interrupted while cloning mini.test")
	assert(vim.uv.kill(tonumber(read("cloning")), 0) ~= 0)
	assert.same({}, staged_clones())
	assert(vim.uv.fs_stat(root .. "/first") == nil)
end)

T["an unusable clone is reported"] = function()
	assert(vim.uv.fs_unlink(root .. "/.tests/mini.test"))
	vim.fn.mkdir(root .. "/.tests/mini.test/lua", "p")
	local code, output = run("", { spec("first", "") })
	assert.same(1, code)
	includes(output, "is not a usable mini.test clone")
end

contained_case("overlapping cold runs never use a partial clone", function()
	shim_clone('while [ ! -f go ]; do sleep 0.01; done; [ "$NEOPLANE_TEST_WORKERS" ] || sleep 0.3')
	local specs = { spec("first", ""), spec("second", "") }
	local direct_run, pooled_run = start("", { specs[1] }), start(one_worker, specs)
	wait_for("clones", #"clone\nclone\n")
	assert(vim.uv.fs_stat(root .. "/.tests/mini.test") == nil)
	write("go", "")
	for _, run in ipairs({
		{ direct_run, "Total number of cases:" },
		{ pooled_run, "2 spec files passed, 0 failed" },
	}) do
		local code, output = finish(run[1])
		assert(code == 0, output)
		includes(output, run[2])
	end
	assert.same({ root .. "/.tests/mini.test" }, staged_clones())
end)

return T
