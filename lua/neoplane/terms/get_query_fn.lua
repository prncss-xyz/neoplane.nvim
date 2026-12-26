local M = {}

M.any = function()
	return true
end

local function normalize_dir(dir)
	local normalized = vim.fs.normalize(dir)
	if normalized ~= "/" then
		normalized = normalized:gsub("/+$", "")
	end
	return normalized
end

local function is_ancestor(ancestor, dir)
	return ancestor == dir or vim.startswith(dir, ancestor == "/" and "/" or ancestor .. "/")
end

local function is_dir_match(dir, query_dir)
	if type(dir) ~= "string" or type(query_dir) ~= "string" then
		return false
	end
	local normalized_dir = normalize_dir(dir)
	local normalized_query = normalize_dir(query_dir)
	if is_ancestor(normalized_dir, normalized_query) then
		return true
	end
	if type(vim.env.HOME) == "string" and normalized_query == vim.fs.normalize(vim.env.HOME) then
		return false
	end
	return is_ancestor(normalized_query, normalized_dir)
end

local function matches_dir(query_dir, item_dir)
	if type(query_dir) == "table" and vim.islist(query_dir) then
		return vim.iter(query_dir):any(function(dir)
			return is_dir_match(item_dir, dir)
		end)
	end
	return is_dir_match(item_dir, query_dir)
end

function M.get_query_fn(query)
	return function(item)
		for k, v in pairs(query) do
			if k == "prompt" or k == "workflow" or k == "on_success" or k == "on_failure" then
			elseif type(v) == "function" then
				if not v(item) then
					return false
				end
			elseif k == "cwd" then
				if not matches_dir(v, item[k]) then
					return false
				end
			elseif type(v) == "table" and vim.islist(v) then
				if not vim.tbl_contains(v, item[k]) then
					return false
				end
			elseif item[k] ~= v then
				return false
			end
		end
		return true
	end
end

return M
