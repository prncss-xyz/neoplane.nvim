local discovery = require("neoplane.helpers.discovery")
local M = {}
local has_lyaml, lyaml = pcall(require, "lyaml")
local mike_farah_yq

local function run_yq(args, input)
	local command = { "yq" }
	vim.list_extend(command, args)
	local result = discovery.process(command, { stdin = input, text = true })
	if result.code ~= 0 or result.signal ~= 0 then
		local outcome = string.format("yq failed with code %d and signal %d", result.code, result.signal)
		error(result.stderr ~= "" and result.stderr or outcome, 0)
	end
	return result.stdout
end

local function is_mike_farah_yq()
	if mike_farah_yq == nil then
		mike_farah_yq = run_yq({ "--version" }):find("mikefarah", 1, true) ~= nil
	end
	return mike_farah_yq
end

local function decode(text)
	if has_lyaml then
		return lyaml.load(text)
	end
	local args = is_mike_farah_yq() and { "-o=json", "." } or { "." }
	local output = run_yq(args, text)
	if output:match("^%s*$") then
		return nil
	end
	local value = vim.json.decode(output)
	return value ~= vim.NIL and value or nil
end

local function encode(value)
	if has_lyaml then
		local document = lyaml.dump({ value })
		return assert(document:match("^%-%-%-\n(.-)%.%.%.\n?$"))
	end
	local args = is_mike_farah_yq() and { "-p=json", "-o=yaml", "." } or { "-y", "." }
	return vim.trim(run_yq(args, vim.json.encode(value)))
end

local function frontmatter_lines(lines)
	if lines[1] ~= "---" and lines[1] ~= "---\r" then
		return nil
	end

	for index = 2, #lines do
		local line = lines[index]:gsub("\r$", "")
		if line == "---" or line == "..." then
			return {
				last_line = index,
				text = table.concat(vim.list_slice(lines, 2, index - 1), "\n"),
			}
		end
	end

	error("unterminated YAML frontmatter")
end

local function frontmatter(bufnr)
	return frontmatter_lines(vim.api.nvim_buf_get_lines(bufnr, 0, -1, false))
end

function M.write_lines(lines, value)
	assert(type(value) == "table", "Markdown frontmatter must be a YAML mapping")
	local current = frontmatter_lines(lines)
	if vim.tbl_isempty(value) then
		if current then
			local last_line = current.last_line
			if lines[last_line + 1] == "" then
				last_line = last_line + 1
			end
			return vim.list_slice(lines, last_line + 1)
		end
		return lines
	end

	local replacement = { "---" }
	vim.list_extend(replacement, vim.split(encode(value), "\n", { plain = true, trimempty = true }))
	table.insert(replacement, "---")
	if lines[1] == "---\r" then
		replacement = vim.tbl_map(function(line)
			return line .. "\r"
		end, replacement)
	end
	if current then
		vim.list_extend(replacement, vim.list_slice(lines, current.last_line + 1))
	else
		table.insert(replacement, "")
		vim.list_extend(replacement, lines)
	end
	return replacement
end

function M.read(bufnr)
	local result = frontmatter(bufnr or 0)
	if not result then
		return {}
	end

	return decode(result.text) or {}
end

function M.read_lines(lines)
	local result = frontmatter_lines(lines)
	if not result then
		return {}
	end
	return decode(result.text) or {}
end

function M.read_file(path)
	return M.read_lines(vim.fn.readfile(path))
end

function M.write(bufnr, value)
	bufnr = bufnr or 0
	local lines = vim.api.nvim_buf_get_lines(bufnr, 0, -1, false)
	vim.api.nvim_buf_set_lines(bufnr, 0, -1, false, M.write_lines(lines, value))
end

function M.write_file(path, value, lines)
	vim.fn.writefile(M.write_lines(lines or vim.fn.readfile(path), value), path)
end

return M
