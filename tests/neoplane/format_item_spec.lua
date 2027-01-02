local T = MiniTest.new_set()

T["terminal item formatting"] = MiniTest.new_set()

T["terminal item formatting"]["does not mark commands without a terminal as working"] = function()
	local format_item = require("neoplane.terms.format_item").format_item(false)
	local item = {
		key = "test",
		instance_count = 1,
		display_name = "test",
	}

	assert(vim.startswith(format_item(item), "  "))
end

T["terminal item formatting"]["shows an icon of the same width for every status"] = function()
	local format_item = require("neoplane.terms.format_item").format_item
	local icons = {
		preparing = "◌ ",
		idle = "○ ",
		working = "● ",
		blocked = "! ",
		success = "✔ ",
		failure = "✗ ",
		killed = "■ ",
	}
	for status, icon in pairs(icons) do
		local item = { key = "test", instance_count = 1, display_name = "test", cwd = "/tmp", status = status }
		local identifier = "test:1" .. string.rep(" ", 14)
		assert.same(icon .. identifier, format_item(false, false)(item))
		assert.same(icon .. identifier .. " (/tmp)", format_item(true)(item))
		assert.same(2, vim.fn.strdisplaywidth(icon))
	end
end

T["terminal item formatting"]["does not repeat the task name as its title"] = function()
	local format_item = require("neoplane.terms.format_item").format_item(false)
	local item = {
		key = "run:feat-flat",
		instance_count = 1,
		display_name = "run:feat-flat",
		title = "run:feat-flat",
	}

	assert(not format_item(item):find("—", 1, true))
end

T["terminal item formatting"]["does not repeat the type of a term without a key as its name"] = function()
	local format_item = require("neoplane.terms.format_item").format_item(false)
	local item = { type = "input", instance_count = 2, display_name = "input", title = "input", status = "idle" }

	assert.same("○ input:2" .. string.rep(" ", 13), format_item(item))
end

T["terminal item formatting"]["marks unseen terminals after the identifier"] = function()
	local format_item = require("neoplane.terms.format_item").format_item(false)
	local item = {
		key = "agent",
		instance_count = 1,
		status = "working",
		display_name = "agent",
		changed = 1,
	}

	assert(format_item(item):find("agent:1*", 1, true))
	item.changed = nil
	assert(not format_item(item):find("agent:1*", 1, true))
end

return T
