local M = {}
local panel_utils = require("neoplane.helpers.panel")

local neoterm_config = require("neoplane.config")
local config = neoterm_config.term_panel
local ensure_dir = require("neoplane.helpers.ensure_dir").ensure_dir
local format_item = require("neoplane.terms.format_item").format_item(false, false)
local get_query_fn = require("neoplane.terms.get_query_fn").get_query_fn

local states = {}
local highlight_namespace = vim.api.nvim_create_namespace("neoplane-panel")
local empty_message = "No matching terminals"
local last_query = {}

-- URL icon matching adapted from MeanderingProgrammer/render-markdown.nvim.
local hyperlink_icon = "󰌹 "
local link_icons = {
	{ icon = "󰖟 ", pattern = "^http" },
	{ icon = " ", pattern = "apple%.com", kind = "url" },
	{ icon = "󰙯 ", pattern = "discord%.com", kind = "url" },
	{ icon = "󰊤 ", pattern = "github%.com", kind = "url" },
	{ icon = "󰮠 ", pattern = "gitlab%.com", kind = "url" },
	{ icon = "󰊭 ", pattern = "google%.com", kind = "url" },
	{ icon = " ", pattern = "ycombinator%.com", kind = "url" },
	{ icon = "󰌻 ", pattern = "linkedin%.com", kind = "url" },
	{ icon = " ", pattern = "microsoft%.com", kind = "url" },
	{ icon = " ", pattern = "neovim%.io", kind = "url" },
	{ icon = "󰑍 ", pattern = "reddit%.com", kind = "url" },
	{ icon = "󰒱 ", pattern = "slack%.com", kind = "url" },
	{ icon = "󰓌 ", pattern = "stackoverflow%.com", kind = "url" },
	{ icon = " ", pattern = "steampowered%.com", kind = "url" },
	{ icon = " ", pattern = "twitter%.com", kind = "url" },
	{ icon = "󰖬 ", pattern = "wikipedia%.org", kind = "url" },
	{ icon = " ", pattern = "x%.com", kind = "url" },
	{ icon = "󰗃 ", pattern = "youtube[^.]*%.com", kind = "url" },
	{ icon = "󰗃 ", pattern = "youtu%.be", kind = "url" },
}

local function url_icon(url)
	local selected
	for _, option in ipairs(link_icons) do
		local matches
		if option.kind == "url" then
			local prefix = url:match("^(.*)" .. option.pattern)
			if prefix then
				prefix = prefix:gsub("^https?://", "", 1):gsub("^www%.", "", 1)
				local last = prefix:sub(-1)
				matches = last == "" or last == "."
			end
		else
			matches = url:find(option.pattern) ~= nil
		end
		if matches and (not selected or #option.pattern > #selected.pattern) then
			selected = option
		end
	end
	return selected and selected.icon or hyperlink_icon
end

local function current_tab()
	return vim.api.nvim_get_current_tabpage()
end

local function valid_win(win)
	return win and vim.api.nvim_win_is_valid(win)
end

local function valid_buf(buf)
	return buf and vim.api.nvim_buf_is_valid(buf)
end

local function selected_instance(state)
	if not valid_win(state.win) then
		return state.selected_instance
	end
	local row = vim.api.nvim_win_get_cursor(state.win)[1]
	local selected = state.rows[row]
	return selected and selected.instance_count or state.selected_instance
end

local function release(state)
	if state.unsubscribe then
		state.unsubscribe()
		state.unsubscribe = nil
	end
	if state.unsubscribe_auto then
		state.unsubscribe_auto()
		state.unsubscribe_auto = nil
	end
	if state.refresh_timer then
		state.refresh_timer:stop()
		state.refresh_timer:close()
		state.refresh_timer = nil
	end
	if states[state.tab] == state then
		states[state.tab] = nil
	end
end

local function close(state)
	release(state)
	if valid_win(state.win) then
		vim.api.nvim_win_close(state.win, false)
	end
	if valid_buf(state.buf) then
		vim.api.nvim_buf_delete(state.buf, { force = true })
	end
end

local function path_steps(dir)
	local home = vim.env.HOME
	local root = dir:sub(1, 1) == "/" and "/" or nil
	local path = root
	local rest = root and dir:sub(2) or dir

	if home and (dir == home or dir:sub(1, #home + 1) == home .. "/") then
		root = "~"
		path = home
		rest = dir:sub(#home + 2)
	end

	local steps = {}
	if root then
		table.insert(steps, { name = root, path = path })
	end
	for name in rest:gmatch("[^/]+") do
		path = path == "/" and path .. name or (path and path .. "/" .. name or name)
		table.insert(steps, { name = name, path = path })
	end
	return steps
end

local function display_dir(dir)
	local home = vim.env.HOME
	if home and home ~= "" and (dir == home or dir:sub(1, #home + 1) == home .. "/") then
		return "~" .. dir:sub(#home + 1)
	end
	return dir
end

local function status_age(term)
	if not term.status_changed_at then
		return nil
	end
	local minutes = math.floor(os.difftime(os.time(), term.status_changed_at) / 60)
	if minutes < 1 then
		return nil
	end
	if minutes < 60 then
		return minutes .. "m"
	end
	return math.floor(minutes / 60) .. "h"
end

local function task_subtitle(dir)
	local paths = require("neoplane.terms.artifacts.paths")
	local dirs = neoterm_config.dirs
	local projects = dirs and dirs.projects
	if not projects or not dirs.artifacts then
		return nil
	end
	local checkout = vim.fs.root(dir, ".git")
	local task = checkout and paths.checkout_task(checkout)
	if not task then
		return nil
	end
	local lines = vim.fn.readfile(task)
	local start = 1
	if lines[1] == "---" then
		for index = 2, #lines do
			if lines[index] == "---" or lines[index] == "..." then
				start = index + 1
				break
			end
		end
		if start == 1 then
			return nil
		end
	end
	for index = start, #lines do
		if vim.trim(lines[index]) ~= "" then
			return lines[index]
		end
	end
end

local function create_rows(items, format, git_statuses, width)
	local root = { children = {}, items = {} }
	for _, item in ipairs(items) do
		local node = root
		for _, step in ipairs(path_steps(item.cwd)) do
			if not node.children[step.name] then
				node.children[step.name] = { children = {}, cwd = step.path, name = step.name, items = {} }
			end
			node = node.children[step.name]
		end
		table.insert(node.items, item)
	end

	local rows = {}
	local seen_urls = {}
	local subtitles = {}
	local function append_items(node)
		table.sort(node.items, function(a, b)
			local a_key = a.key or ""
			local b_key = b.key or ""
			if a_key ~= b_key then
				return a_key < b_key
			end
			return (a.instance_count or 0) < (b.instance_count or 0)
		end)
		for _, item in ipairs(node.items) do
			local highlight = "NeoTreeFileName"
			if item.status == "failure" then
				highlight = "DiagnosticError"
			elseif item.changed then
				highlight = "DiagnosticWarn"
			end
			table.insert(rows, {
				instance_count = item.instance_count,
				item = item,
				text = format(item),
				status = item.status,
				highlight = highlight,
			})
			if item.title then
				table.insert(rows, {
					instance_count = item.instance_count,
					item = item,
					text = item.title,
					highlight = "Comment",
					title = true,
				})
			end
			if subtitles[item.cwd] == nil then
				subtitles[item.cwd] = task_subtitle(item.cwd) or false
			end
			if subtitles[item.cwd] then
				table.insert(rows, {
					instance_count = item.instance_count,
					item = item,
					text = subtitles[item.cwd],
					highlight = "Comment",
					task_subtitle = true,
				})
			end
			for _, url in ipairs(item.term.url or {}) do
				if not seen_urls[url] then
					seen_urls[url] = true
					table.insert(rows, {
						instance_count = item.instance_count,
						item = item,
						text = url_icon(url) .. url,
						highlight = "Comment",
						url = url,
					})
				end
			end
		end
	end
	local function append_directory(node)
		local icon = "󰉋 "
		local text = icon .. display_dir(node.cwd)
		local git_status = git_statuses[node.cwd]
		if git_status and git_status ~= "" then
			local padding = math.max(1, width - vim.fn.strdisplaywidth(text) - vim.fn.strdisplaywidth(git_status))
			text = text .. string.rep(" ", padding) .. git_status
		end
		table.insert(rows, {
			cwd = node.cwd,
			text = text,
			highlights = {
				{ start_col = 0, end_col = #icon, group = "NeoTreeDirectoryIcon" },
				{ start_col = #icon, end_col = -1, group = "NeoTreeDirectoryName" },
			},
		})
	end
	local function append(node)
		if #node.items > 0 then
			append_directory(node)
			append_items(node)
		end
		local names = vim.tbl_keys(node.children)
		table.sort(names)
		for _, name in ipairs(names) do
			local child = node.children[name]
			append(child)
		end
	end
	append(root)

	local status_column = 0
	for _, row in ipairs(rows) do
		if row.status then
			status_column = math.max(status_column, vim.fn.strdisplaywidth(row.text))
		end
	end
	for _, row in ipairs(rows) do
		if row.status then
			local padding = status_column - vim.fn.strdisplaywidth(row.text) + 1
			local age = status_age(row.item.term)
			local status = age and row.status .. " " .. age or row.status
			row.text = row.text .. string.rep(" ", padding) .. "(" .. status .. ")"
		end
	end
	return rows
end

local refresh

local git_status_order = { "conflicted", "stashed", "deleted", "renamed", "modified", "staged", "untracked" }

local function format_git_status(output)
	local counts = {}
	local function increment(name, count)
		counts[name] = (counts[name] or 0) + (count or 1)
	end

	for line in output:gmatch("[^\r\n]+") do
		if line:match("^## stash ") then
			increment("stashed", tonumber(line:match("(%d+)$")) or 0)
		elseif vim.startswith(line, "## ") then
			increment("ahead", tonumber(line:match("ahead (%d+)")) or 0)
			increment("behind", tonumber(line:match("behind (%d+)")) or 0)
		elseif line:sub(1, 2) == "??" then
			increment("untracked")
		elseif line:sub(1, 2) ~= "!!" then
			local status = line:sub(1, 2)
			local x, y = status:sub(1, 1), status:sub(2, 2)
			if status:match("^(DD|AU|UD|UA|DU|AA|UU)$") then
				increment("conflicted")
			else
				if x ~= " " then
					increment("staged")
				end
				if x == "R" or y == "R" then
					increment("renamed")
				elseif x == "D" or y == "D" then
					increment("deleted")
				elseif y == "M" or y == "T" then
					increment("modified")
				end
			end
		end
	end

	local parts = {}
	for _, name in ipairs(git_status_order) do
		if (counts[name] or 0) > 0 then
			table.insert(parts, neoterm_config.git_status_icons[name])
		end
	end

	local ahead, behind = counts.ahead or 0, counts.behind or 0
	if ahead > 0 and behind > 0 then
		table.insert(parts, neoterm_config.git_status_icons.diverged)
	elseif ahead > 0 then
		table.insert(parts, neoterm_config.git_status_icons.ahead)
	elseif behind > 0 then
		table.insert(parts, neoterm_config.git_status_icons.behind)
	end
	return table.concat(parts)
end

local function record_no_git_status(state, dir)
	state.git_statuses[dir] = { checked_at = os.time(), value = false }
end

local function update_git_status(state, dir)
	local cached = state.git_statuses[dir]
	if cached and os.time() - cached.checked_at < 30 then
		return
	end
	if not vim.uv.fs_stat(dir) then
		record_no_git_status(state, dir)
		return
	end
	state.git_statuses[dir] = { checked_at = os.time(), pending = true }
	vim.system({ "git", "rev-parse", "--show-toplevel" }, { cwd = dir, text = true }, function(root_result)
		local root = vim.trim(root_result.stdout or "")
		if root_result.code ~= 0 or vim.fs.normalize(root) ~= vim.fs.normalize(dir) then
			vim.schedule(function()
				record_no_git_status(state, dir)
			end)
			return
		end
		local spawned, err = pcall(
			vim.system,
			{ "git", "status", "--porcelain=v1", "--branch", "--show-stash" },
			{ cwd = dir, text = true },
			function(result)
				local status = result.code == 0 and format_git_status(result.stdout or "") or false
				vim.schedule(function()
					state.git_statuses[dir] = { checked_at = os.time(), value = status }
					refresh(state)
				end)
			end
		)
		if not spawned then
			if vim.uv.fs_stat(dir) then
				error(err, 0)
			end
			vim.schedule(function()
				record_no_git_status(state, dir)
				refresh(state)
			end)
		end
	end)
end

local function render(state)
	if states[state.tab] ~= state or not valid_buf(state.buf) then
		return
	end

	local focused = state.focused_instance
	local instance_count = focused or selected_instance(state)
	state.focused_instance = nil
	local previous_row
	if not focused and valid_win(state.win) then
		previous_row = state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
	end
	local items = state.deps.items(state.query)
	local git_statuses = {}
	for dir, cached in pairs(state.git_statuses) do
		git_statuses[dir] = cached.value
	end
	local width = valid_win(state.win) and vim.api.nvim_win_get_width(state.win) or state.deps.width
	local rows = create_rows(items, state.deps.format, git_statuses, width)
	for _, row in ipairs(rows) do
		if row.cwd then
			update_git_status(state, row.cwd)
		end
	end
	rows = panel_utils.filter_rows(rows, state.filter)
	local waiting = require("neoplane.terms.artifacts.auto").auto_status()
	if waiting then
		table.insert(rows, 1, { text = waiting, highlight = "DiagnosticInfo" })
	end
	local lines = vim.tbl_map(function(row)
		return row.text
	end, rows)
	if #lines == 0 then
		lines = { empty_message }
	end

	vim.bo[state.buf].modifiable = true
	vim.api.nvim_buf_set_lines(state.buf, 0, -1, false, lines)
	vim.bo[state.buf].modifiable = false
	vim.api.nvim_buf_clear_namespace(state.buf, highlight_namespace, 0, -1)
	for index, row in ipairs(rows) do
		if row.highlight then
			vim.api.nvim_buf_set_extmark(state.buf, highlight_namespace, index - 1, 0, {
				end_col = #row.text,
				hl_group = row.highlight,
			})
		end
		for _, highlight in ipairs(row.highlights or {}) do
			vim.api.nvim_buf_set_extmark(state.buf, highlight_namespace, index - 1, highlight.start_col, {
				end_col = highlight.end_col == -1 and #row.text or highlight.end_col,
				hl_group = highlight.group,
			})
		end
	end
	state.rows = rows
	state.selected_instance = instance_count

	if panel_utils.highlight_filter(state, highlight_namespace) then
		return
	end
	if not valid_win(state.win) then
		return
	end
	local target
	if previous_row then
		for index, row in ipairs(rows) do
			if
				row.instance_count == previous_row.instance_count
				and row.cwd == previous_row.cwd
				and row.title == previous_row.title
				and row.task_subtitle == previous_row.task_subtitle
				and row.url == previous_row.url
			then
				target = index
				break
			end
		end
	end
	if not target then
		target = 1
		for index, row in ipairs(rows) do
			if (instance_count and row.instance_count == instance_count) or (not instance_count and row.item) then
				target = index
				break
			end
		end
	end
	target = math.min(target, #lines)
	if vim.api.nvim_win_get_cursor(state.win)[1] ~= target then
		vim.api.nvim_win_set_cursor(state.win, { target, 0 })
	end
end

refresh = function(state)
	if state.refresh_pending then
		return
	end
	state.refresh_pending = true
	vim.schedule(function()
		state.refresh_pending = false
		render(state)
	end)
end

local function focus_selected(state)
	local row = vim.api.nvim_win_get_cursor(state.win)[1]
	local selected = state.rows[row]
	if not selected then
		return
	end
	state.selected_instance = selected.instance_count
	if selected.url then
		neoterm_config.browser(selected.url)
	elseif selected.item then
		selected.item.term:focus()
	elseif selected.cwd then
		ensure_dir(selected.cwd)
	end
end

local function restart_selected(state)
	local selected = state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
	if selected and selected.item then
		selected.item.term:restart()
	end
end

local function kill_selected(state)
	local selected = state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
	if selected and selected.url then
		local urls = selected.item.term.url
		for index, url in ipairs(urls) do
			if url == selected.url then
				table.remove(urls, index)
				break
			end
		end
		render(state)
	elseif selected and selected.item then
		selected.item.term:kill()
	end
end

local function create_in_selected_dir(state)
	local selected = state.rows[vim.api.nvim_win_get_cursor(state.win)[1]]
	if not selected then
		return
	end
	local dir = selected.item and selected.item.cwd or selected.cwd
	if dir and state.deps.create_in_dir then
		state.deps.create_in_dir(dir)
	end
end

local function get_dependencies(history, subscribe, create_in_dir)
	return {
		items = function(query)
			return history.filter(get_query_fn(query))
		end,
		subscribe = subscribe,
		create_in_dir = create_in_dir,
		format = format_item,
		width = config.width,
	}
end

local function open(query, history, subscribe, create_in_dir)
	local deps = get_dependencies(history, subscribe, create_in_dir)
	local tab = current_tab()
	vim.cmd(string.format("topleft %dvsplit", deps.width))
	local win = vim.api.nvim_get_current_win()
	local buf = vim.api.nvim_create_buf(false, true)
	vim.api.nvim_win_set_buf(win, buf)

	vim.bo[buf].bufhidden = "wipe"
	vim.bo[buf].buftype = "nofile"
	vim.bo[buf].filetype = "neoplane-panel"
	vim.bo[buf].swapfile = false
	vim.bo[buf].modifiable = false
	vim.wo[win][0].cursorline = true
	vim.wo[win][0].number = false
	vim.wo[win][0].relativenumber = false
	vim.wo[win][0].signcolumn = "no"
	vim.wo[win][0].winfixwidth = true
	vim.wo[win][0].winfixbuf = true
	vim.wo[win][0].wrap = false

	local state = {
		tab = tab,
		win = win,
		buf = buf,
		query = vim.deepcopy(query or {}),
		deps = deps,
		rows = {},
		git_statuses = {},
	}
	states[tab] = state

	local operations = {
		filter = function(panel)
			panel_utils.open_filter(panel, {
				render = function()
					render(panel)
				end,
				valid = function()
					return states[panel.tab] == panel
				end,
				same = function(row, selected)
					return row.instance_count == selected.instance_count
						and row.cwd == selected.cwd
						and row.title == selected.title
						and row.task_subtitle == selected.task_subtitle
						and row.url == selected.url
				end,
				accept = function()
					focus_selected(panel)
				end,
			})
		end,
		focus = focus_selected,
		restart = restart_selected,
		kill = kill_selected,
		create = create_in_selected_dir,
		close = close,
	}
	panel_utils.bind(state, config.keybindings, operations)
	vim.api.nvim_create_autocmd("BufWipeout", {
		buffer = buf,
		once = true,
		callback = function()
			release(state)
		end,
	})

	state.refresh_timer = vim.uv.new_timer()
	state.refresh_timer:start(
		60000,
		60000,
		vim.schedule_wrap(function()
			refresh(state)
		end)
	)

	state.unsubscribe = deps.subscribe(function(event, item)
		if event.type == "focus" and item then
			state.focused_instance = item.instance_count
		end
		if
			event.type == "create"
			or event.type == "focus"
			or event.type == "status"
			or event.type == "title"
			or event.type == "url"
			or event.type == "cwd"
			or event.type == "detach"
		then
			refresh(state)
		end
	end)
	state.unsubscribe_auto = require("neoplane.terms.artifacts.auto").subscribe_auto(function()
		refresh(state)
	end)
	render(state)
end

function M.toggle(query, history, subscribe, create_in_dir)
	last_query = vim.deepcopy(query or {})
	local tab = current_tab()
	local state = states[tab]
	if state and valid_win(state.win) then
		close(state)
		return
	end
	if state then
		release(state)
	end
	open(last_query, history, subscribe, create_in_dir)
end

function M.open(history, subscribe, create_in_dir)
	local tab = current_tab()
	local state = states[tab]
	if state and valid_win(state.win) then
		vim.api.nvim_set_current_win(state.win)
		return
	end
	if state then
		release(state)
	end
	open(last_query, history, subscribe, create_in_dir)
end

return M
