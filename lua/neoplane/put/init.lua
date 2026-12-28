local M = {}
local path_utils = require("neoplane.put.path")

local vars = {
	artifacts = function(ctx, instance)
		local artifact_cwd = require("neoplane.terms.artifacts.cwd")
		local folder = ctx.artifact_dir or (instance and instance.artifact_dir)
		if folder then
			return path_utils.home_relative(folder)
		end
		local path = vim.fs.abspath(vim.fn.expand(ctx.cwd or ctx.path))
		if artifact_cwd.contains(path) then
			local folder = require("neoplane.terms.artifacts.paths").is_directory(path) and path or vim.fs.dirname(path)
			return path_utils.home_relative(folder)
		end
		local project_dir = artifact_cwd.resolve(path) or vim.fs.root(path, ".git")
		local folder = project_dir and artifact_cwd.for_checkout(project_dir)
		if folder then
			return path_utils.home_relative(folder)
		end
		local latest = assert(
			artifact_cwd.latest_in(require("neoplane.config").dirs.artifacts),
			"Artifact project not found and no artifact file is open"
		)
		return path_utils.home_relative(vim.fs.dirname(latest.path))
	end,
	column = function(ctx)
		return ctx.col
	end,
	directory = function(ctx)
		return vim.fn.fnamemodify(ctx.path, ":h")
	end,
	extension = function(ctx)
		return vim.fn.fnamemodify(ctx.path, ":e")
	end,
	filename = function(ctx)
		return vim.fn.fnamemodify(ctx.path, ":t")
	end,
	filetype = function(ctx)
		return vim.bo[ctx.bufnr].filetype
	end,
	row = function(ctx)
		return ctx.row
	end,
	nvim_messages = function()
		local messages = vim.split(vim.api.nvim_exec2("messages", { output = true }).output, "\n", { plain = true })
		while messages[#messages] == "" do
			table.remove(messages)
		end
		return messages[#messages] or ""
	end,
	selection_span = function(ctx, instance)
		local selection = ctx.selection or require("neoplane.put.selection").get(ctx)
		return require("neoplane.put.selection").span(selection, instance)
	end,
	selection_contents = function(ctx)
		local selection = ctx.selection or require("neoplane.put.selection").get(ctx)
		return selection.contents
	end,
	path = require("neoplane.put.position").path,
	line = require("neoplane.put.position").row,
	position = require("neoplane.put.position").position,
	hunk = require("neoplane.put.hunk").hunk,
	project_diagnostic = require("neoplane.put.diagnostics").get_diagnostics("project"),
	file_diagnostic = require("neoplane.put.diagnostics").get_diagnostics("file"),
	next_diagnostic = require("neoplane.put.diagnostics").get_diagnostics("next"),
}

function M.capture(str)
	local invocation = {}
	if str:find("{selection_span}", 1, true) or str:find("{selection_contents}", 1, true) then
		invocation.selection = require("neoplane.put.selection").capture()
	end
	return invocation
end

local location_vars = { path = true, line = true, position = true }

---@param locate? fun(ctx: table): table context of `{path}`, `{line}` and `{position}`, which is `ctx` when absent
function M.expand(str, ctx, instance, locate)
	local location
	return (
		string.gsub(str, "{([%a_][%w_]*)}", function(key)
			local var = assert(vars[key], "unknown template variable: " .. key)
			if locate and location_vars[key] then
				location = location or locate(ctx)
				return var(location, instance)
			end
			return var(ctx, instance)
		end)
	)
end

function M.expand_values(value, ctx)
	if type(value) == "string" then
		return M.expand(value, ctx)
	end
	if type(value) == "table" then
		return vim.tbl_map(function(item)
			return M.expand_values(item, ctx)
		end, value)
	end
	return value
end

---Text of `str` for a term. Its locations name the file of `source`, as a term with a cwd reads it.
---@param str string
---@param source table? context when the text was sent; the context of the term when absent
---@return fun(ctx: table, instance: table?): string
function M.template(str, source)
	return function(ctx, instance)
		local function locate()
			local from = source or ctx
			if from.file == "" or from.file:match("^%a[%w+.-]*://") then
				return from
			end
			return vim.tbl_extend("force", from, { path = path_utils.location(from.file, instance.cwd) })
		end
		return M.expand(str, ctx, instance, instance and instance.cwd and locate)
	end
end

return M
