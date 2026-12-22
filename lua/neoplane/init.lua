local M = {}

function M.setup(config)
	local current = require("neoplane.config")
	local merged = vim.tbl_deep_extend("force", current, config or {})
	for k in pairs(current) do
		current[k] = nil
	end
	for k, v in pairs(merged) do
		current[k] = v
	end
	vim.api.nvim_create_user_command("NeoplaneToggleLayout", M.toggle_layout, {
		desc = "Switch the terminal layout between float and split",
	})
	vim.schedule(require("neoplane.debug_worktree").install)
end

---Set the terminal layout for every terminal until Neovim exits; the config keeps its default.
---A shown terminal moves to a host in the new layout without restarting, in the tabpage of the
---previous host; that host is focused only when the previous one was.
---@param layout neoplane.TerminalLayout
function M.set_layout(layout)
	require("neoplane.terms.host").set_layout(layout)
end

---Switch the terminal layout between `"float"` and `"split"`, as `set_layout` does.
function M.toggle_layout()
	require("neoplane.terms.host").toggle_layout()
end

---Select and persist the default agent for subsequent launches using vim.ui.select.
function M.select_agent()
	require("neoplane.agent_selection").select()
end

return M
