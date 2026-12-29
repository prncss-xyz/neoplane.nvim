#!/usr/bin/env -S nvim -l

local root = vim.uv.cwd()

local explicit = vim.list.unique(vim.tbl_filter(function(path)
	return path:match("_spec%.lua$") ~= nil
end, _G.arg))
local specs = #explicit > 0 and explicit or vim.fn.globpath("tests", "**/*_spec.lua", true, true)

if (vim.env.NEOPLANE_TEST_WORKERS or "") ~= "" and #explicit ~= 1 then
	dofile(vim.fs.joinpath(root, "tests", "runner", "contained.lua")).run(root, specs)
end

local test_path = dofile(vim.fs.joinpath(root, "tests", "runner", "mini_test.lua")).ensure(root)

vim.env.GIT_CONFIG_COUNT = "2"
vim.env.GIT_CONFIG_KEY_0 = "commit.gpgsign"
vim.env.GIT_CONFIG_VALUE_0 = "false"
vim.env.GIT_CONFIG_KEY_1 = "tag.gpgsign"
vim.env.GIT_CONFIG_VALUE_1 = "false"

vim.opt.rtp:prepend(root)
vim.opt.rtp:prepend(test_path)

local MiniTest = require("mini.test")
local lua_assert = assert

MiniTest.setup({
	collect = {
		find_files = function()
			return specs
		end,
	},
})

_G.assert = setmetatable({
	same = MiniTest.expect.equality,
}, {
	__call = function(_, ...)
		return lua_assert(...)
	end,
})

MiniTest.run()
