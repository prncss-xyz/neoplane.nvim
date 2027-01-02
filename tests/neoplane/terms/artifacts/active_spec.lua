local child = MiniTest.new_child_neovim()

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			child.restart({ "-u", "NONE" })
			child.lua([[
				package.path = vim.fn.getcwd() .. "/lua/?.lua;" .. vim.fn.getcwd() .. "/lua/?/init.lua;" .. package.path
				artifacts = vim.fn.tempname()
				require("neoplane.config").dirs = { artifacts = artifacts }
				function task_file(directory)
					local folder = vim.fs.joinpath(artifacts, directory)
					vim.fn.mkdir(folder, "p")
					local path = vim.fs.joinpath(folder, "task.md")
					assert(vim.fn.writefile({}, path) == 0)
					return path
				end
			]])
		end,
		post_case = function()
			child.lua([[vim.fn.delete(artifacts, "rf")]])
		end,
		post_once = child.stop,
	},
})

T["a task stays active while any owner remains, busy or not, and its scope is qualified by its project"] = function()
	child.lua([[
		local active = require("neoplane.terms.artifacts.active")
		local changes = 0
		active.subscribe(function() changes = changes + 1 end)
		local function expect(count, projects, scopes, expected_changes)
			local occupancy = active.occupancy()
			local actual = { occupancy.count, vim.tbl_keys(occupancy.projects), {}, changes }
			for scope in pairs(occupancy.scopes) do
				table.insert(actual[3], (scope:gsub("%z", " ")))
			end
			table.sort(actual[2])
			table.sort(actual[3])
			assert(vim.deep_equal(actual, { count, projects, scopes, expected_changes }), vim.inspect(actual))
		end
		local first, second, other, third = {}, {}, {}, {}
		local task, unscoped, misc = task_file("alpha/one/a"), task_file("alpha"), task_file("beta/misc/b")
		active.add(task, "alpha", first)
		active.add(task, "alpha", second)
		active.add(unscoped, "alpha", other)
		active.add(misc, "beta", third)
		expect(3, { "alpha", "beta" }, { "alpha misc", "alpha one", "beta misc" }, 3)
		active.set_busy(task, first, false)
		assert(active.is_busy(task) and changes == 3)
		active.set_busy(task, second, false)
		assert(active.has(task) and not active.is_busy(task) and changes == 4)
		active.remove(task, first)
		expect(3, { "alpha", "beta" }, { "alpha misc", "alpha one", "beta misc" }, 4)
		active.remove(task, second)
		active.remove(task, second)
		active.set_busy(task, second, true)
		expect(2, { "alpha", "beta" }, { "alpha misc", "beta misc" }, 5)
		active.remove(unscoped, other)
		active.remove(misc, third)
		expect(0, {}, {}, 7)
	]])
end

T["discounted terms preserve busy state and reservations occupy until released"] = function()
	child.lua([[
		local active = require("neoplane.terms.artifacts.active")
		local path = task_file("alpha/one/a")
		local first, second, reservation = {}, {}, {}
		active.add(path, "alpha", first, true)
		active.add(path, "alpha", second, true)
		active.set_discounted({ [path] = true })
		assert(active.has(path) and active.is_busy(path) and not active.occupies(path))
		assert(active.occupancy().count == 0)
		active.add(path, "alpha", reservation)
		assert(active.occupies(path) and active.occupancy().count == 1)
		active.remove(path, reservation)
		assert(not active.occupies(path) and active.is_busy(path))
		active.set_discounted({})
		assert(active.occupancy().count == 1)
		active.remove(path, first)
		active.remove(path, second)
		assert(active.occupancy().count == 0)
	]])
end

T["discounted terms alone do not make the session busy, and a change of that alone is reported"] = function()
	child.lua([[
		local active = require("neoplane.terms.artifacts.active")
		local path, changes = task_file("alpha/one/a"), 0
		local term, reservation = {}, {}
		active.add(path, "alpha", term, true)
		active.add(path, "alpha", reservation)
		active.subscribe(function() changes = changes + 1 end)
		assert(not active.set_discounted({ [path] = true }) and active.any_busy())
		active.set_busy(path, reservation, false)
		assert(active.occupies(path) and active.is_busy(path) and not active.any_busy() and changes == 1)
		assert(active.set_discounted({}) and active.any_busy())
		assert(active.set_discounted({ [path] = true }) and not active.any_busy())
		active.remove(path, reservation)
		assert(not active.occupies(path) and not active.any_busy() and changes == 2)
		active.add("other", "beta", {})
		assert(active.any_busy())
	]])
end

return T
