---@alias neoplane.ExitPolicy "close"|"keep"|"keep_on_error"|"restart"

---@type table<neoplane.ExitPolicy, fun(exit_code: integer): boolean>
local policies = {
	close = function()
		return true
	end,
	keep = function()
		return false
	end,
	keep_on_error = function(exit_code)
		return exit_code == 0
	end,
	restart = function()
		return false
	end,
}

---Whether a term with `exit_policy` closes by itself, by the exit code of what it ran.
---@param exit_policy neoplane.ExitPolicy
---@return fun(exit_code: integer): boolean
return function(exit_policy)
	return assert(policies[exit_policy], "Unknown exit policy: " .. exit_policy)
end
