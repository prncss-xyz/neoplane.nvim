local M = {}

local function lines(text)
	return vim.split(text, "\n", { plain = true })
end

local function is_horizontal_rule(line)
	local trimmed = vim.trim(line)
	return #trimmed >= 3
		and trimmed:find("[─━═╌╍┄┅┈┉─━]") ~= nil
		and trimmed:find("[%w%p]") == nil
end

local function join_from(xs, index)
	return table.concat(vim.list_slice(xs, index), "\n")
end

local function bottom_lines(text, count)
	local xs = lines(text)
	return join_from(xs, math.max(1, #xs - count + 1))
end

local function bottom_non_empty(text, count)
	local xs = lines(text)
	local found = 0
	for index = #xs, 1, -1 do
		if vim.trim(xs[index]) ~= "" then
			found = found + 1
			if found == count then
				return join_from(xs, index)
			end
		end
	end
	return found > 0 and text or ""
end

local function top_non_empty(text, count)
	local xs = lines(text)
	local found = 0
	for index, line in ipairs(xs) do
		if vim.trim(line) ~= "" then
			found = found + 1
			if found == count then
				return table.concat(vim.list_slice(xs, 1, index), "\n")
			end
		end
	end
	return found > 0 and text or ""
end

local function after_last_horizontal_rule(text)
	local xs = lines(text)
	for index = #xs, 1, -1 do
		if is_horizontal_rule(xs[index]) then
			return join_from(xs, index + 1)
		end
	end
	return text
end

local function prompt_box_top(xs)
	local found = 0
	for index = #xs, 1, -1 do
		if is_horizontal_rule(xs[index]) then
			found = found + 1
			if found == 2 then
				return index
			end
		end
	end
end

local function prompt_box_body(text)
	local xs = lines(text)
	local top = prompt_box_top(xs)
	if not top then
		return ""
	end
	for index = top + 1, #xs do
		if is_horizontal_rule(xs[index]) then
			return table.concat(vim.list_slice(xs, top + 1, index - 1), "\n")
		end
	end
	return table.concat(vim.list_slice(xs, top + 1), "\n")
end

local function above_prompt_box(text)
	local xs = lines(text)
	local top = prompt_box_top(xs)
	return top and table.concat(vim.list_slice(xs, 1, top - 1), "\n") or text
end

local function last_non_empty(text)
	local xs = lines(text)
	for index = #xs, 1, -1 do
		if vim.trim(xs[index]) ~= "" then
			return xs[index]
		end
	end
	return ""
end

local function prompt_index(xs, pattern)
	local ok, regex = pcall(vim.regex, pattern)
	if not ok then
		return nil
	end
	for index = #xs, 1, -1 do
		if regex:match_str(xs[index]) ~= nil then
			return index
		end
	end
end

local function block_marker_index(xs, before)
	for index = before, 1, -1 do
		if
			vim.iter({ "•", "■", "✗", "✓" }):any(function(marker)
				return vim.startswith(xs[index], marker)
			end)
		then
			return index
		end
	end
end

local function region(text, spec, prompt_marker, osc)
	if spec == "osc_title" then
		return osc.title or ""
	end
	if spec == "osc_progress" then
		return osc.progress or ""
	end
	if spec == "osc_shell_phase" then
		return osc.shell_phase or ""
	end
	if spec == "osc_shell_exit_code" then
		return osc.shell_exit_code or ""
	end
	if not spec or spec == "whole_recent" then
		return text
	end
	local count = spec:match("^bottom_lines%((%d+)%)$")
	if count then
		return bottom_lines(text, tonumber(count))
	end
	count = spec:match("^bottom_non_empty_lines%((%d+)%)$")
	if count then
		return bottom_non_empty(text, tonumber(count))
	end
	count = spec:match("^top_non_empty_lines%((%d+)%)$")
	if count then
		return top_non_empty(text, tonumber(count))
	end
	if spec == "after_last_horizontal_rule" then
		return after_last_horizontal_rule(text)
	end
	if spec == "prompt_box_body" then
		return prompt_box_body(text)
	end
	if spec == "above_prompt_box" then
		return above_prompt_box(text)
	end
	if spec == "last_non_empty_above_prompt_box" then
		return last_non_empty(above_prompt_box(text))
	end

	local xs = lines(text)
	local prompt = prompt_index(xs, prompt_marker)
	if spec == "after_last_prompt_marker" then
		return prompt and table.concat(vim.list_slice(xs, prompt + 1), "\n") or text
	end
	if spec == "before_current_prompt_marker" then
		return prompt and table.concat(vim.list_slice(xs, 1, prompt - 1), "\n") or text
	end
	if spec == "whole_recent_without_current_prompt_marker" then
		return prompt and "" or text
	end
	if spec == "current_prompt_block_marker" or spec == "after_current_prompt_block_marker" then
		local block = prompt and block_marker_index(xs, prompt - 1)
		if spec == "current_prompt_block_marker" then
			return block and xs[block] or ""
		end
		return block and join_from(xs, block) or ""
	end
	return ""
end

local function regex_matches(pattern, text)
	local ok, regex = pcall(vim.regex, pattern)
	return ok and regex:match_str(text) ~= nil
end

local function line_regex_matches(pattern, text)
	local ok, regex = pcall(vim.regex, pattern)
	if not ok then
		return false
	end
	return vim.iter(lines(text)):any(function(line)
		return regex:match_str(line) ~= nil
	end)
end

-- True when the byte suffix of `tail` at `suffix_bytes` starts at a token
-- boundary: either at the start of the line or preceded by a non-word char.
-- Keeps status-word matching from firing inside longer words (e.g. a tail of
-- "brunning" must not count as "running").
local function token_suffix_boundary(tail, suffix_bytes)
	if #tail <= suffix_bytes then
		return true
	end
	local before = tail:sub(-suffix_bytes - 1, -suffix_bytes - 1)
	return before:find("%w") == nil
end

-- Matches when a line ends with `needle`, allowing the line to be cut mid-word:
-- the tail may equal a leading chunk of the needle (kept at least 3 chars, at
-- most 3 chars cut off) instead of the whole needle. Trailing whitespace and a
-- run of truncation markers ("." or "…") at the end of the line are ignored,
-- so a status bar read as "· runnin..." matches the needle "· running".
local function line_suffix_matches(needle, text)
	if needle == "" then
		return false
	end
	local needle_bytes = #needle
	local needle_chars = vim.fn.strchars(needle)
	return vim.iter(lines(text)):any(function(line)
		local tail = line:gsub("%s+$", ""):gsub("[.…]+$", "")
		if tail:sub(-needle_bytes) == needle and token_suffix_boundary(tail, needle_bytes) then
			return true
		end
		for len = needle_chars - 1, math.max(3, needle_chars - 3), -1 do
			local prefix = vim.fn.strcharpart(needle, 0, len)
			if tail:sub(-#prefix) == prefix and token_suffix_boundary(tail, #prefix) then
				return true
			end
		end
		return false
	end)
end

local function gate_matches(gate, text)
	local lower = text:lower()
	if
		not vim.iter(gate.contains or {}):all(function(needle)
			return lower:find(needle:lower(), 1, true) ~= nil
		end)
	then
		return false
	end
	if not vim.iter(gate.regex or {}):all(function(pattern)
		return regex_matches(pattern, text)
	end) then
		return false
	end
	if not vim.iter(gate.line_regex or {}):all(function(pattern)
		return line_regex_matches(pattern, text)
	end) then
		return false
	end
	if not vim.iter(gate.line_suffix or {}):all(function(needle)
		return line_suffix_matches(needle, text)
	end) then
		return false
	end
	if not vim.iter(gate.all or {}):all(function(nested)
		return gate_matches(nested, text)
	end) then
		return false
	end
	if
		#(gate.any or {}) > 0
		and not vim.iter(gate.any):any(function(nested)
			return gate_matches(nested, text)
		end)
	then
		return false
	end
	return not vim.iter(gate["not"] or {}):any(function(nested)
		return gate_matches(nested, text)
	end)
end

function M.detect(manifest, screen, osc)
	local match
	osc = osc or {}
	local prompt_marker = manifest.prompt_marker_regex or [[^\s*❯]]
	for _, rule in ipairs(manifest.rules or {}) do
		if
			gate_matches(rule, region(screen, rule.region, prompt_marker, osc))
			and (not match or (rule.priority or 0) > (match.priority or 0))
		then
			match = rule
		end
	end
	local status = match and match.status or manifest.default_status
	return {
		status = status,
		visible_idle = match ~= nil and match.visible_idle == true and status == "idle",
		visible_blocker = match ~= nil and match.visible_blocker == true and status == "blocked",
		visible_working = match ~= nil and match.visible_working == true and status == "working",
		skip_state_update = match ~= nil and match.skip_state_update == true,
	}
end

return M
