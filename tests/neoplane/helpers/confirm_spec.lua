local child = MiniTest.new_child_neovim()
local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
				confirm = require("neoplane.helpers.confirm")
				answers = {}
				function record(confirmed)
					table.insert(answers, confirmed)
				end
			]])
		end,
		post_once = child.stop,
	},
})

T["an answer given as the prompt closes wins over the closing"] = MiniTest.new_set({
	parametrize = { { "before" }, { "after" } },
})

T["an answer given as the prompt closes wins over the closing"]["queued the window closes"] = function(order)
	child.lua(
		[[
		local order = ...
		local window
		vim.ui.input = function(_, callback)
			window = vim.api.nvim_open_win(vim.api.nvim_create_buf(false, true), true, { split = "below" })
			vim.keymap.set("n", "<CR>", function()
				local function queue() vim.schedule(function() callback("y") end) end
				if order == "before" then queue() end
				vim.api.nvim_win_close(window, true)
				if order == "after" then queue() end
			end, { buffer = true })
		end
		confirm("Sure?", record)
		vim.api.nvim_feedkeys(vim.keycode("<CR>"), "xt", false)
		vim.wait(300)
		assert(vim.deep_equal(answers, { true }), vim.inspect(answers))
	]],
		{ order }
	)
end

T["only the first answer counts"] = MiniTest.new_set({ parametrize = { { "y", "n" }, { "n", "y" } } })

T["only the first answer counts"]["for answers"] = function(first, second)
	child.lua(
		[[
		local first, second = ...
		vim.ui.input = function(_, callback)
			callback(first)
			callback(second)
		end
		confirm("Sure?", record)
		assert(vim.deep_equal(answers, { first == "y" }), vim.inspect(answers))
	]],
		{ first, second }
	)
end

return T
