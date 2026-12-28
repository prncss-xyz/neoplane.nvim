local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
		end,
		post_once = child.stop,
	},
})

T["direct prompts run with input"] = function()
	child.lua([[local scheduled
		local input_callback
		local captured

		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
		package.loaded["neoplane.config"] = { prompts = {} }
		vim.schedule = function(callback) scheduled = callback end
		vim.ui.input = function(_, callback) input_callback = callback end

		require("neoplane.prompts").run(function(input, prompt)
			input(prompt, function(contents) captured = { contents, prompt } end)
		end, "task")
		assert(scheduled)
		scheduled()
		assert(input_callback)
		input_callback("new task")
		result = captured
	]])

	assert.same({ "new task", "task" }, child.lua_get("result"))
end

T["typed input preserves the nil selection argument and forwards completion"] = function()
	child.lua([[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		package.loaded["neoplane.config"] = { prompts = {} }
		local scheduled
		vim.schedule = function(callback) scheduled = callback end
		local finish = function() end
		require("neoplane.prompts").run(function(input)
			input("task", function(contents, selection, completion)
				assert(contents == "draft" and selection == nil and completion == finish)
				called = true
			end, function(_, callback) callback("draft", finish) end)
		end)
		scheduled()
		assert(called)
	]])
end

T["prompts run after a callback waited while a buffer detached"] =
	MiniTest.new_set({ parametrize = { { "run" }, { "prompt" } } })
T["prompts run after a callback waited while a buffer detached"]["from"] = function(operation)
	child.lua(
		[[
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		local function contents() vim.cmd("new") end
		package.loaded["neoplane.config"] = { prompts = { window = contents } }
		package.loaded["neoplane.terms"] = { resolve_put_query = function(query) return query end }
		vim.ui.select = function(choices, _, callback) callback(choices[1]) end
		local detaching = vim.api.nvim_create_buf(false, true)
		vim.api.nvim_buf_attach(detaching, false, { on_detach = function() vim.wait(50) end })
		require("neoplane.prompts")[...](contents)
		vim.api.nvim_buf_delete(detaching, { force = true })
		assert(vim.wait(1000, function() return #vim.api.nvim_list_wins() == 2 end, 5), vim.v.errmsg)
		assert(vim.v.errmsg == "", vim.v.errmsg)
	]],
		{ operation }
	)
end

local lines = { "abcdefgh", "abcdefghijklmnop", "a", "abcde", "", "abcdefghijk" }
local pad = string.rep(" ", 15)
local full = { "cdefgh", "cdefghijklmnop", pad, "cde", pad, "cdefghijk" }

local function capture(buffer, cursor, keys)
	child.lua(
		[[
		local buffer, cursor = ...
		package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. package.path
		package.loaded["neoplane.config"] = { prompts = {} }
		vim.api.nvim_buf_set_lines(0, 0, -1, false, buffer)
		vim.api.nvim_win_set_cursor(0, cursor)
		vim.keymap.set("x", "Z", function()
			require("neoplane.prompts").run(function(input)
				input("task", function(contents) captured = contents end)
			end)
		end)
	]],
		{ buffer, cursor }
	)
	child.type_keys(keys, "Z")
	assert(child.lua_get("vim.wait(1000, function() return captured ~= nil end)"))
	return vim.split(child.lua_get("captured"), "\n", { plain = true })
end

T["a blockwise $ selection is captured to the end of every line"] = function()
	assert.same(full, capture(lines, { 1, 2 }, "<C-v>5j$"))
end

T["a blockwise $ selection made upwards is captured to the end of every line"] = function()
	assert.same(full, capture(lines, { 6, 2 }, "<C-v>5k$"))
end

T["a blockwise $ selection anchored right of the cursor line starts at the cursor column"] = function()
	assert.same({ "defgh", "defghijkl", "" }, capture({ "abcdefgh", "abcdefghijkl", "abc" }, { 1, 6 }, "<C-v>2j$"))
end

T["a blockwise $ selection measures tabs and wide characters in screen columns"] = function()
	assert.same(
		{ "defghijklmnopqrst", "     \tx", " 語テキストです", "lo" },
		capture({ "abcdefghijklmnopqrst", "\t\tx", "日本語テキストです", "héllo" }, { 1, 3 }, "<C-v>3j$")
	)
end

T["a blockwise $ selection anchored past a linebreak wrap is captured to the end of every line"] = function()
	child.lua([[
		vim.o.columns = 20
		vim.wo.linebreak = true
	]])
	local buffer = { "aaaaaaaaaaaaaaa bbbbbbbbbb end", string.rep("c", 35) }

	assert.same({ "end", "cccccccc" }, capture(buffer, { 1, 27 }, "<C-v>j$"))
	assert.same(true, child.lua_get("vim.wo.linebreak"))
end

T["a blockwise selection that left $ keeps its width"] = function()
	assert.same({ "cde", "cde", "   ", "cde" }, capture(lines, { 1, 2 }, "<C-v>3j$h"))
end

return T
