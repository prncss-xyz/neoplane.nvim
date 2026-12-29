local M = {}

local config = require("neoplane.config")
local templates = require("neoplane.term_templates")

function M.get_commands(filter, cwd, callback, prefer_direct, forking, on_failure, before_discovery)
	cwd = cwd or vim.fn.getcwd()
	local instance_count = vim.v.count1
	local commands = vim.deepcopy(config.commands)
	local function matching(all_commands, static_only)
		local res = {}
		for k, v in pairs(all_commands) do
			if type(v) == "table" then
				v = vim.tbl_extend("force", {}, v)
			elseif type(v) == "function" then
				if static_only then
					v = nil
				else
					v = v()
					all_commands[k] = v
				end
			end
			if type(v) == "string" then
				v = { cmd = v }
			end
			if v then
				v.key = k
				v.display_name = v.display_name or k
				v.tag = v.tag or k
				v.idle_timeout = v.idle_timeout or config.idle_timeout
				v.instance_count = instance_count
				v.cwd = v.cwd or cwd
				if filter(v) then
					res[k] = v
				end
			end
		end
		return res
	end
	local providers = config.templates or {}
	if before_discovery and prefer_direct then
		local known = matching(commands, true)
		if next(known) then
			return callback(known)
		end
	end
	local file, filetype
	if #providers > 0 then
		file, filetype = vim.api.nvim_buf_get_name(0), vim.bo.filetype
	end
	local function discover()
		if prefer_direct or #providers == 0 then
			local direct = matching(commands)
			if next(direct) or #providers == 0 then
				return callback(direct)
			end
		end
		templates.add_commands(commands, providers, {
			agents = config.agents,
			cwd = cwd,
			file = file,
			filetype = filetype,
			steps = require("neoplane.terms.artifacts.steps").all(),
		}, function(all_commands)
			callback(matching(all_commands))
		end, forking, on_failure)
	end
	local has_factory = vim.iter(vim.tbl_values(commands)):any(function(command)
		return type(command) == "function"
	end)
	if before_discovery and (#providers > 0 or has_factory) then
		return before_discovery(discover)
	end
	discover()
end

return M
