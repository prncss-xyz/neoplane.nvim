local text_lock = require("neoplane.helpers.text_lock")

---Run `command`, then call `callback` in the main loop with its result, once Neovim accepts changes, or at once with nil and
---the reason when it cannot start.
---@param command string[]
---@param opts vim.SystemOpts
---@param callback fun(result: vim.SystemCompleted?, err: string?)
return function(command, opts, callback)
	local ok, err = pcall(vim.system, command, opts, function(result)
		text_lock.schedule(function()
			callback(result)
		end)
	end)
	if not ok then
		callback(nil, tostring(err))
	end
end
