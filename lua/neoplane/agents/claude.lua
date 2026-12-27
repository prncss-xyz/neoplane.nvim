local function add_model(cmd, opts)
	if opts.model then
		vim.list_extend(cmd, { "--model", opts.model })
	end
	if opts.effort then
		vim.list_extend(cmd, { "--effort", opts.effort })
	end
end

local function add_sandboxed(cmd)
	vim.list_extend(cmd, {
		"--dangerously-skip-permissions",
		"--settings",
		vim.json.encode({ sandbox = { enabled = false } }),
	})
end

return {
	writable_dirs = {
		vim.env.CLAUDE_CONFIG_DIR or "~/.claude",
	},
	osc_status = true,
	skill = "/%s",
	headless = function(opts)
		local cmd = { "claude", "-p" }
		add_model(cmd, opts)
		if opts.sandbox then
			add_sandboxed(cmd)
		else
			vim.list_extend(cmd, { "--permission-mode", "acceptEdits", "--allowedTools", "Bash" })
			for _, dir in ipairs(opts.git_dirs or {}) do
				vim.list_extend(cmd, { "--add-dir", dir })
			end
			if opts.artifacts_dir then
				vim.list_extend(cmd, { "--add-dir", opts.artifacts_dir })
			end
		end
		vim.list_extend(cmd, { "--", opts.prompt })
		return cmd
	end,
	builder = function(opts)
		local cmd = { "claude" }
		if opts.sandbox then
			add_sandboxed(cmd)
		end
		if opts.resume then
			if opts.title then
				vim.list_extend(cmd, { "--resume", opts.title })
			else
				table.insert(cmd, "--continue")
			end
		elseif opts.title then
			vim.list_extend(cmd, { "--name", opts.title })
		end
		add_model(cmd, opts)
		if opts.prompt then
			table.insert(cmd, opts.prompt)
		end
		return cmd
	end,
}
