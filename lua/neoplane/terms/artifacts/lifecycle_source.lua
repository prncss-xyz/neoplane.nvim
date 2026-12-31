local uv = vim.uv
local M = {}
local pending = {}
---Last parsed text of each source, by resolved path, so that checking an unchanged source again runs no YAML command.
---@type table<string, { text: string, bom: string, lines: string[], metadata: table }>
local documents = {}
local utf8_bom = "\239\187\191"

---@class neoplane.LifecycleSource
---@field task string directory task file used for resolution
---@field names string[] configured source names in order
---@field path string winning artifact path used to launch
---@field identity string resolved path used for claims and dirty buffers
---@field markdown boolean

local function file(path)
	local stat, _, code = uv.fs_stat(path)
	return stat and stat.type == "file", code
end

function M.directory_task(task)
	return vim.fs.basename(task) == "task.md" and not not file(task)
end

local function inspection_failure(path, code)
	if code and code ~= "ENOENT" and code ~= "ENOTDIR" then
		return "cannot inspect " .. path .. ": " .. code
	end
end

local function winner(task, names)
	if not M.directory_task(task) then
		local _, code = file(task)
		return nil, "new lifecycle runs require a directory task", inspection_failure(task, code)
	end
	local folder = vim.fs.dirname(task)
	for index = #names, 1, -1 do
		local candidate = vim.fs.normalize(vim.fs.joinpath(folder, names[index]))
		local exists, code = file(candidate)
		if exists then
			return candidate
		end
		local failure = inspection_failure(candidate, code)
		if failure then
			return nil, "cannot inspect source " .. candidate, failure
		end
	end
	return nil, "no configured source file exists"
end

local function buffers(identity)
	return vim.tbl_filter(function(buf)
		if not vim.api.nvim_buf_is_loaded(buf) then
			return false
		end
		local name = vim.api.nvim_buf_get_name(buf)
		return name ~= "" and uv.fs_realpath(name) == identity
	end, vim.api.nvim_list_bufs())
end

local function dirty(identity)
	for _, buf in ipairs(buffers(identity)) do
		if vim.bo[buf].modified then
			return true
		end
	end
	return false
end

local function read(path)
	local handle, err = io.open(path, "rb")
	if not handle then
		return nil, err
	end
	local text, read_error = handle:read("*a")
	handle:close()
	return text, read_error and path .. ": " .. read_error
end

-- This check performs no work that can yield or call user code.
local function current(selection, claim, guard)
	local path, reason, failure = winner(selection.task, selection.names)
	if path == nil then
		return reason, failure
	end
	if path ~= selection.path or uv.fs_realpath(path) ~= selection.identity then
		return "the winning source changed"
	end
	if guard and not guard() then
		return "automatic presence no longer holds the auto lock"
	end
	if selection.markdown then
		local owner = pending[selection.identity]
		if owner and owner ~= claim then
			return "the source already has a pending run"
		end
		if dirty(selection.identity) then
			return "the source has unsaved edits"
		end
	end
end

local function approved(selection, claim, guard)
	local reason, failure = current(selection, claim, guard)
	if reason then
		return nil, reason, failure
	end
	local text, read_error = read(selection.identity)
	if not text then
		return nil, "cannot read the source frontmatter", "cannot read the source: " .. read_error
	end
	local document = documents[selection.identity]
	local unchanged = document ~= nil and document.text == text
	if not unchanged then
		local bom = vim.startswith(text, utf8_bom) and utf8_bom or ""
		local lines = vim.split(text:sub(#bom + 1), "\n", { plain = true })
		local ok, metadata = pcall(require("neoplane.yaml").read_lines, lines)
		if not ok or type(metadata) ~= "table" then
			local problem = ok and "it is not a mapping" or vim.trim(tostring(metadata))
			return nil, "the source has invalid frontmatter", "cannot parse the frontmatter of " .. selection.path .. ": " .. problem
		end
		document = { text = text, bom = bom, lines = lines, metadata = metadata }
		documents[selection.identity] = document
	end
	if document.metadata.step ~= nil then
		return nil, "the source already has a saved step marker"
	end
	if document.metadata.approved ~= true then
		return nil, "the source requires saved approved: true"
	end
	if unchanged then
		return document
	end
	-- The YAML backend can run the event loop. Do not trust an approval read before it returned.
	reason, failure = current(selection, claim, guard)
	if reason then
		return nil, reason, failure
	end
	if read(selection.identity) ~= text then
		return nil, "the source changed while reading approval"
	end
	return document
end

---Why `selection` cannot start a run now, nil when it can.
---@return string? refusal
---@return string? failure what went wrong when the refusal comes from being unable to inspect, read or parse the source
function M.check(selection, guard, claim)
	if not selection.markdown then
		return current(selection, nil, guard)
	end
	local _, reason, failure = approved(selection, claim, guard)
	return reason, failure
end

---Resolve the winning source without reading frontmatter or yielding.
---@return neoplane.LifecycleSource?
---@return string? failure what went wrong when the sources could not be inspected
function M.resolve(step, task)
	local names = type(step.source) == "table" and vim.list_slice(step.source) or { step.source }
	local path, _, failure = winner(task, names)
	local identity = path and uv.fs_realpath(path)
	if identity then
		return { task = task, names = names, path = path, identity = identity, markdown = vim.endswith(path, ".md") }
	end
	return nil, failure
end

---Select an eligible source. Carry it through checkout and dispatch without redirecting.
---@return neoplane.LifecycleSource?
function M.select(step, task)
	local selection = M.resolve(step, task)
	return selection and not M.check(selection) and selection or nil
end

---Reserve approval against aliases and concurrent attempts until preparation or refresh finishes.
function M.reserve(selection)
	local identity = selection.identity
	if pending[identity] then
		return nil
	end
	local claim = {}
	pending[identity] = claim
	return claim, function()
		if pending[identity] == claim then
			pending[identity] = nil
		end
	end
end

---Replace the canonical file without exposing a half-written marker or changing any buffer.
local function replace(path, text)
	assert(uv.fs_access(path, "W"))
	local mode = assert(uv.fs_stat(path)).mode
	local fd, temporary = uv.fs_mkstemp(vim.fs.joinpath(vim.fs.dirname(path), ".neoplane-step-XXXXXX"))
	assert(fd, temporary)
	local ok, err = pcall(function()
		assert(uv.fs_fchmod(fd, bit.band(mode, 511)))
		assert(uv.fs_write(fd, text, 0) == #text, "incomplete write to " .. temporary)
		assert(uv.fs_fsync(fd))
	end)
	local closed, close_error = uv.fs_close(fd)
	if ok and closed then
		ok, err = uv.fs_rename(temporary, path)
	elseif ok then
		ok, err = closed, close_error
	end
	if not ok then
		uv.fs_unlink(temporary)
		error(err, 0)
	end
end

---Persist the claim, independently of refreshing editor buffers. Returns a normal refusal for stale state.
---@return string? refusal, string? committed
function M.record(selection, claim, label, guard, cancelled)
	local document, reason = approved(selection, claim, guard)
	if not document then
		return reason
	end
	if cancelled() then
		return
	end
	local metadata = vim.tbl_extend("force", document.metadata, {
		step = label,
		time = os.date("!%Y-%m-%dT%H:%M:%SZ"),
	})
	local ok, lines = pcall(require("neoplane.yaml").write_lines, document.lines, metadata)
	if cancelled() then
		return
	end
	reason = current(selection, claim, guard)
	if reason then
		return reason
	end
	if read(selection.identity) ~= document.text then
		return "the source changed before recording the step marker"
	end
	if not ok then
		error(lines, 0)
	end
	local text = document.bom .. table.concat(lines, "\n")
	replace(selection.identity, text)
	return nil, text
end

---A reload can run user autocmds. Validate against this run's saved marker, not the pre-commit document.
function M.check_recorded(selection, claim, guard, text)
	local reason = current(selection, claim, guard)
	if reason then
		return reason
	end
	if read(selection.identity) ~= text then
		return "the source changed after recording the step marker"
	end
end

function M.refresh(selection, cancelled)
	for _, buf in ipairs(buffers(selection.identity)) do
		if cancelled() then
			return
		end
		if
			vim.api.nvim_buf_is_loaded(buf)
			and not vim.bo[buf].modified
			and uv.fs_realpath(vim.api.nvim_buf_get_name(buf)) == selection.identity
		then
			vim.api.nvim_buf_call(buf, function()
				vim.cmd("silent edit!")
			end)
		end
	end
end

return M
