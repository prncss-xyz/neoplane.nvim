local M = {}

local worker_timeout_ms = 10 * 60 * 1000
local probe_timeout_ms = 10 * 1000

--- Runs the worker as a child of `sh`, which stays the first process in the PID namespace. With `exec`, Neovim would take
--- that place, where Linux drops fatal signals it sends itself and orphans it does not know stay unreaped. `sh` also
--- turns death by signal `n` into exit code `128 + n`, which `describe_failure` decodes.
---
--- Unset variables:
--- - `NVIM`: `vim.system` sets it to the coordinator's server address, so the worker would seem nested in that Neovim.
--- - `NEOPLANE_TEST_WORKERS`: a spec that runs `scripts/test` itself must not inherit the opt-in.
--- - `XDG_RUNTIME_DIR`: Neovim names its default socket there after its PID, and PIDs repeat across namespaces.
local worker_script = [[
exec >"$1" 2>&1
shift
unset NVIM NEOPLANE_TEST_WORKERS XDG_RUNTIME_DIR
"$@"
exit $?
]]

--- Prefixes a command with its own PID namespace: when the first process in it exits, Linux kills all the others. The
--- caller keeps its user ID, because file permissions would not apply to a mapped root user.
---@param cmd string[]
---@return string[]
local function contain(cmd)
	return vim.list_extend({
		"unshare",
		"--user",
		"--map-current-user",
		"--pid",
		"--fork",
		"--kill-child",
		"--",
	}, cmd)
end

---@param process table
local function require_support(process)
	local function unsupported(reason)
		error(
			"Contained test workers are not available: "
				.. vim.trim(reason)
				.. "\nThey need Linux, `unshare` from util-linux 2.35 or later and unprivileged user namespaces; see tests/README.md."
				.. "\nUnset NEOPLANE_TEST_WORKERS to run the specs directly.",
			0
		)
	end
	if vim.fn.executable("unshare") == 0 then
		unsupported("`unshare` is not installed.")
	end
	local result = process.run(contain({ "true" }), { timeout_ms = probe_timeout_ms, on_interrupt = function() end })
	if not result then
		unsupported("`unshare` did not finish.")
	elseif result.code ~= 0 or result.signal ~= 0 then
		unsupported("`unshare` could not create namespaces.\n" .. result.stderr)
	end
end

---@param result? vim.SystemCompleted
---@param launched boolean
---@return string?
local function describe_failure(result, launched)
	if not result then
		return ("timed out after %g s"):format(worker_timeout_ms / 1000)
	elseif not launched then
		return "could not be launched: " .. vim.trim(result.stderr)
	elseif result.signal ~= 0 then
		return "killed by signal " .. result.signal
	elseif result.code > 128 and result.code <= 128 + 64 then
		return "killed by signal " .. result.code - 128
	elseif result.code ~= 0 then
		return "failed with exit code " .. result.code
	end
end

---@param survivors? integer
---@return string
local function describe_survivors(survivors)
	return survivors and ("; process group %d is still running"):format(survivors) or ""
end

--- Runs each spec file in its own Neovim and PID namespace, one at a time, then exits Neovim.
---@param root string
---@param specs string[]
function M.run(root, specs)
	if vim.env.NEOPLANE_TEST_WORKERS ~= "1" then
		error("NEOPLANE_TEST_WORKERS must be 1, the only supported number of contained workers.", 0)
	end
	local process = dofile(vim.fs.joinpath(root, "tests", "runner", "process.lua"))
	require_support(process)
	dofile(vim.fs.joinpath(root, "tests", "runner", "mini_test.lua")).ensure(root)

	local runs = vim.fs.joinpath(root, ".tests", "runs")
	vim.fn.mkdir(runs, "p")
	local logs = assert(vim.uv.fs_mkdtemp(vim.fs.joinpath(runs, os.date("%Y%m%d-%H%M%S-XXXXXX"))))

	local failed = 0
	for index, spec in ipairs(specs) do
		local log = vim.fs.joinpath(logs, ("%03d-%s"):format(index, vim.fs.basename(spec):sub(1, -5)))
		local output_log, nvim_log = log .. ".output.log", log .. ".nvim.log"
		local function report(outcome)
			local output = vim.uv.fs_stat(output_log) and vim.fn.readblob(output_log) or ""
			io.stdout:write(
				("%s %s\n%s\nOutput: %s\nNeovim log: %s\n\n"):format(spec, outcome, output, output_log, nvim_log)
			)
			io.stdout:flush()
		end

		local cmd = contain({
			"sh",
			"-c",
			worker_script,
			"sh",
			output_log,
			vim.v.progpath,
			"-l",
			"tests/minit.lua",
			"--",
			spec,
		})
		local result, survivors = process.run(cmd, {
			env = { NVIM_LOG_FILE = nvim_log },
			timeout_ms = worker_timeout_ms,
			on_interrupt = function(survivors)
				report("was interrupted" .. describe_survivors(survivors))
			end,
		})
		local failure = describe_failure(result, vim.uv.fs_stat(output_log) ~= nil)
		if failure or survivors then
			failed = failed + 1
			report((failure or "passed") .. describe_survivors(survivors))
		end
	end

	io.stdout:write(("%d spec files passed, %d failed. Logs: %s\n"):format(#specs - failed, failed, logs))
	io.stdout:flush()
	vim.cmd.cquit({ count = failed > 0 and 1 or 0 })
end

return M
