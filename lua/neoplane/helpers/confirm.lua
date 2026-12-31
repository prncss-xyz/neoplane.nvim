--- Ask a yes/no question; only an explicit "y" confirms. `callback` is called once: the first answer wins, and closing
--- the window `vim.ui.input` opened and left current, without answering, declines.
--- @param prompt string
--- @param callback fun(confirmed: boolean)
return function(prompt, callback)
	local answered = false
	local function answer(confirmed)
		if not answered then
			answered = true
			callback(confirmed)
		end
	end
	local windows = vim.api.nvim_list_wins()
	vim.ui.input({ prompt = prompt .. " [y/N]: " }, function(input)
		answer(input == "y")
	end)
	local window = vim.api.nvim_get_current_win()
	if answered or vim.tbl_contains(windows, window) then
		return
	end
	vim.api.nvim_create_autocmd("WinClosed", {
		pattern = tostring(window),
		once = true,
		callback = function()
			vim.defer_fn(function()
				answer(false)
			end, 100)
		end,
	})
end
