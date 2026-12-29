local MiniTest = require("mini.test")

local repo = vim.uv.cwd()
local supported = vim.system({
	"sh",
	"-c",
	"unshare --user --map-current-user --pid --fork --kill-child true",
})
	:wait().code == 0
local one_worker = "1"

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

local record_worker = [[vim.fn.writefile({ vim.uv.fs_readlink("/proc/self") }, "worker")]]

local start_descendants = [[
	local script = "trap '' TERM HUP; read pid rest < /proc/self/stat; echo $pid > %s; while :; do sleep 0.1; done"
	vim.fn.jobstart({ "sh", "-c", script:format("terminal") }, { term = true })
	vim.system({ "setsid", "sh", "-c", script:format("session") .. " & exit" })
	vim.uv.spawn("sh", { args = { "-c", script:format("holder") }, stdio = { nil, 1, 2 } }, function() end)
	assert(vim.wait(5000, function()
		return vim.iter({ "terminal", "session", "holder" }):all(function(name)
			local stat = vim.uv.fs_stat(name)
			return stat ~= nil and stat.size > 0
		end)
	end, 10))
	vim.fn.writefile({ "ready" }, "ready")
]]

local function descendants()
	return vim.iter({ "worker", "terminal", "session", "holder" })
		:filter(function(name)
			return vim.uv.fs_stat("/proc/" .. vim.trim(read(name))) ~= nil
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
	local code, output = run(one_worker, { first, second, first })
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
	local ending_spec = spec("ending", record_worker .. start_descendants .. endings[ending])
	local other = spec("other", 'vim.fn.writefile({ "ran" }, "other")')
	local code, output = run(one_worker, { ending_spec, other })
	assert.same({}, descendants())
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

contained_case("an interruption cleans up and starts nothing more", function(signal)
	local interrupted = spec("interrupted", record_worker .. start_descendants .. "vim.wait(20000)")
	local process = start(one_worker, { interrupted, spec("other", 'vim.fn.writefile({ "ran" }, "other")') })
	wait_for("ready")
	process:kill(signal)
	process:kill(signal)
	local code, output = finish(process)
	assert.same({}, descendants())
	assert(code ~= 0 and code ~= 124, output)
	assert.same(1, occurrences(output, "tests/interrupted_spec.lua was interrupted"))
	assert.same(1, occurrences(output, "Output: "))
	assert(vim.uv.fs_stat(root .. "/other") == nil)
end, { { "sigint" }, { "sigterm" }, { "sighup" } })

contained_case("the death of the launcher ends its worker", function()
	shim("unshare", ("[ $$ = 1 ] || echo $$ > launcher\nexec '%s' \"$@\""):format(vim.fn.exepath("unshare")))
	local orphan = spec("orphan", record_worker .. start_descendants .. "vim.wait(20000)")
	local process = start(one_worker, { orphan, spec("other", "") })
	wait_for("ready")
	assert(vim.uv.kill(tonumber(read("launcher")), "sigkill") == 0)
	local code, output = finish(process)
	assert.same({}, descendants())
	assert.same(1, code)
	includes(output, "tests/orphan_spec.lua killed by signal 9")
end)

contained_case("a launch failure is reported and the other specs still run", function()
	shim(
		"unshare",
		([[
case "$*" in
*first_spec.lua*) echo "unshare: no more namespaces" >&2; exit 1 ;;
esac
exec '%s' "$@"]]):format(vim.fn.exepath("unshare"))
	)
	local code, output = run(one_worker, { spec("first", ""), spec("second", 'vim.fn.writefile({ "ran" }, "second")') })
	assert.same(1, code)
	includes(output, "tests/first_spec.lua could not be launched: unshare: no more namespaces")
	includes(output, "1 spec files passed, 1 failed")
	assert.same("ran", read("second"))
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

T["other numbers of workers are rejected"] = MiniTest.new_set({ parametrize = { { "0" }, { "2" }, { "many" } } })
T["other numbers of workers are rejected"]["with"] = function(workers)
	local code, output = run(workers, { spec("first", 'vim.fn.writefile({ "ran" }, "first")'), spec("second", "") })
	assert.same(1, code)
	includes(output, "NEOPLANE_TEST_WORKERS must be 1")
	assert(vim.uv.fs_stat(root .. "/first") == nil)
end

T["a host without namespaces runs directly unless workers are requested"] = MiniTest.new_set({
	parametrize = { { "blocked", "Operation not permitted" }, { "missing", "`unshare` is not installed" } },
})
T["a host without namespaces runs directly unless workers are requested"]["with"] = function(kind, reason)
	local path
	if kind == "blocked" then
		shim("unshare", 'echo "unshare: unshare failed: Operation not permitted" >&2; exit 1')
	else
		path = path_without_unshare()
	end
	local specs = { spec("first", 'vim.fn.writefile({ "ran" }, "first")'), spec("second", "") }
	local env = path and { PATH = path }
	local code, output = run(one_worker, specs, env)
	assert.same(1, code)
	includes(output, reason)
	includes(output, "Unset NEOPLANE_TEST_WORKERS")
	assert(vim.uv.fs_stat(root .. "/first") == nil)

	code, output = run("", specs, env)
	assert(code == 0, output)
	assert.same("ran", read("first"))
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
		case(workers, { spec("first", 'vim.fn.writefile({ "ran" }, "first")'), spec("second", "") })
	end
end

cold_case("a cold run clones once and a warm run reuses the clone", function(workers, specs)
	shim_clone("")
	for _ = 1, 2 do
		local code, output = run(workers, specs)
		assert(code == 0, output)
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
	local direct_run, pooled_run = start("", specs), start(one_worker, specs)
	wait_for("clones", #"clone\nclone\n")
	assert(vim.uv.fs_stat(root .. "/.tests/mini.test") == nil)
	write("go", "")
	for _, process in ipairs({ direct_run, pooled_run }) do
		local code, output = finish(process)
		assert(code == 0, output)
	end
	assert.same({ root .. "/.tests/mini.test" }, staged_clones())
end)

return T
