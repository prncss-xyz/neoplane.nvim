--- Delete a buffer with `config.bdelete`, or force-delete it when `config.bdelete` is not set.
--- @param bufnr integer
return function(bufnr)
	local bdelete = require("neoplane.config").bdelete
	if bdelete then
		bdelete(bufnr)
	else
		vim.api.nvim_buf_delete(bufnr, { force = true })
	end
end
