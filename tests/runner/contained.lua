local M = {}

local worker_timeout_ms = 10 * 60 * 1000
local probe_timeout_ms = 10 * 1000

-- Specs taking at least 10 s, slowest first. Measured on WSL2 at post-split commit 440d780 with
-- a warm mini.test clone and `./scripts/test <spec>` once per file, run serially.
local slow_specs = {
	"tests/neoplane/terms_end_starting_spec.lua", -- 56.390 s
	"tests/neoplane/terms/artifacts/auto_modes_dismissal_spec.lua", -- 27.498 s
	"tests/neoplane/terms/artifacts/rebase_workflow_spec.lua", -- 25.072 s
	"tests/neoplane/terminal_spec.lua", -- 22.719 s
	"tests/neoplane/terms_end_outcome_spec.lua", -- 22.029 s
	"tests/neoplane/create_term_spec.lua", -- 20.437 s
	"tests/neoplane/terms_end_detach_spec.lua", -- 19.720 s
	"tests/neoplane/terms/artifacts/auto_modes_lifecycle_spec.lua", -- 11.965 s
	"tests/runner/contained_spec.lua", -- 11.562 s
	"tests/neoplane/panel_windows_spec.lua", -- 10.224 s
}

--- Runs the worker as a child of `sh`, which stays the first process in the PID namespace. With `exec`, Neovim would take
--- that place, where Linux drops fatal signals it sends itself and orphans it does not know stay unreaped. `sh` also
--- turns death by signal `n` into exit code `128 + n`, which `describe_failure` decodes.
---
--- Unset variables:
--- - `NVIM`: `vim.system` sets it to the coordinator's server address, so the worker would seem nested in that Neovim.
--- - `NEOPLANE_TEST_WORKERS`: a spec that runs `scripts/test` itself must not inherit the override.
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
---@return string? reason Why workers cannot be contained on this host
local function unsupported(process)
	if vim.fn.executable("unshare") == 0 then
		return "`unshare` is not installed."
	end
	local result = process.run(contain({ "true" }), { timeout_ms = probe_timeout_ms, on_interrupt = function() end })
	if not result then
		return "`unshare` did not finish."
	elseif result.code ~= 0 or result.signal ~= 0 then
		return "`unshare` could not create namespaces.\n" .. vim.trim(result.stderr)
	end
end

---@param outcome RunnerOutcome
---@param launched boolean
---@return string? failure Nil when the worker passed
local function describe_failure(outcome, launched)
	local result = outcome.result
	local failure
	if outcome.ending == "interruption" then
		failure = "was interrupted"
	elseif outcome.ending == "timeout" then
		failure = ("timed out after %g s"):format(worker_timeout_ms / 1000)
	elseif not launched then
		failure = "could not be launched: " .. vim.trim(result.stderr)
	elseif result.signal ~= 0 then
		failure = "killed by signal " .. result.signal
	elseif result.code > 128 and result.code <= 128 + 64 then
		failure = "killed by signal " .. result.code - 128
	elseif result.code ~= 0 then
		failure = "failed with exit code " .. result.code
	end
	if outcome.survivors then
		return ("%s; process group %d is still running"):format(failure or "passed", outcome.survivors)
	end
	return failure
end

--- Runs each spec file in its own Neovim and PID namespace, up to the requested limit, then exits Neovim.
--- Returns without running anything when the host cannot contain workers and parallel workers were not requested.
---@param root string
---@param specs string[]
function M.run(root, specs)
	local requested = vim.env.NEOPLANE_TEST_WORKERS or ""
	if requested ~= "" and not requested:match("^[1-8]$") then
		error(("NEOPLANE_TEST_WORKERS must be a whole number from 1 to 8, not %q."):format(requested), 0)
	end
	local workers = requested == "" and 4 or tonumber(requested)
	local process = dofile(vim.fs.joinpath(root, "tests", "runner", "process.lua"))
	local reason = unsupported(process)
	if reason then
		reason = "Contained test workers are not available: "
			.. reason
			.. "\nThey need Linux, `unshare` from util-linux 2.35 or later and unprivileged user namespaces; see tests/README.md.\n"
		if requested ~= "" and workers > 1 then
			error(reason .. "Unset NEOPLANE_TEST_WORKERS to run the specs directly.", 0)
		end
		io.stderr:write(reason .. "Running the specs directly instead.\n")
		return
	end
	dofile(vim.fs.joinpath(root, "tests", "runner", "mini_test.lua")).ensure(root)

	local runs = vim.fs.joinpath(root, ".tests", "runs")
	local created, err, code = vim.uv.fs_mkdir(runs, tonumber("755", 8))
	assert(created or code == "EEXIST", err)
	local logs = assert(vim.uv.fs_mkdtemp(vim.fs.joinpath(runs, os.date("%Y%m%d-%H%M%S-XXXXXX"))))

	local passed, failed, interrupted = 0, 0, 0
	---@param index integer
	---@param spec string
	---@return RunnerJob
	local function job(index, spec)
		local log = vim.fs.joinpath(logs, ("%03d-%s"):format(index, vim.fs.basename(spec):sub(1, -5)))
		local output_log, nvim_log = log .. ".output.log", log .. ".nvim.log"
		return {
			cmd = contain({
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
			}),
			env = { NVIM_LOG_FILE = nvim_log },
			timeout_ms = worker_timeout_ms,
			on_settled = function(outcome)
				local launched = vim.uv.fs_stat(output_log) ~= nil
				local failure = describe_failure(outcome, launched)
				if not failure then
					passed = passed + 1
					return
				elseif outcome.ending == "interruption" then
					interrupted = interrupted + 1
				else
					failed = failed + 1
				end
				io.stdout:write(
					("%s %s\n%s\nOutput: %s\nNeovim log: %s\n\n"):format(
						spec,
						failure,
						launched and vim.fn.readblob(output_log) or "",
						output_log,
						nvim_log
					)
				)
				io.stdout:flush()
			end,
		}
	end
	local function print_totals(suffix)
		io.stdout:write(("%d spec files passed, %d failed%s. Logs: %s\n"):format(passed, failed, suffix, logs))
		io.stdout:flush()
	end

	local priority = {}
	for rank, spec in ipairs(slow_specs) do
		priority[spec] = rank
	end
	local ordered = vim.list_slice(specs)
	table.sort(ordered, function(a, b)
		local first, second = priority[a] or math.huge, priority[b] or math.huge
		if first == second then
			return a < b
		end
		return first < second
	end)
	local jobs = {}
	for index, spec in ipairs(ordered) do
		jobs[index] = job(index, spec)
	end
	process.run_all(jobs, workers, function(not_started)
		print_totals((", %d interrupted, %d not started"):format(interrupted, not_started))
	end)
	print_totals("")
	vim.cmd.cquit({ count = failed > 0 and 1 or 0 })
end

return M
