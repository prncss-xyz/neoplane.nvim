local M = {}

local default_icon = "  "
M.processing_icon = "◌ "

local status_icons = {
	preparing = M.processing_icon,
	idle = "○ ",
	working = "● ",
	blocked = "! ",
	success = "✔ ",
	failure = "✗ ",
	killed = "■ ",
}

local function pad(s, len)
	if #s >= len then
		return s
	end
	return s .. string.rep(" ", len - #s)
end

local function format_dir(dir)
	local home = vim.env.HOME
	if dir == home then
		return "~"
	end
	if dir and home and dir:sub(1, #home + 1) == home .. "/" then
		return "~/" .. dir:sub(#home + 2)
	end
	return dir or ""
end

function M.format_item(global, include_title)
	if include_title == nil then
		include_title = true
	end
	return function(item)
		local res = item.processing and M.processing_icon or status_icons[item.status] or default_icon
		local name = item.key or item.type
		local identifier = name .. ":" .. item.instance_count .. (item.changed and "*" or "")
		res = res .. pad(identifier, 20)
		if item.display_name and item.display_name ~= name then
			res = res .. "  \u{2014}  " .. item.display_name
		end
		if global then
			res = res .. " (" .. format_dir(item.cwd) .. ")"
		end
		if include_title and item.title and item.title ~= name and item.title ~= item.display_name then
			res = res .. "  \u{2014}  " .. item.title
		end
		return res
	end
end

return M
