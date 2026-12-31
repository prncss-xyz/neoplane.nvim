local function add_model(cmd, opts)
	if opts.provider then
		vim.list_extend(cmd, { "--config", "model_provider=" .. vim.json.encode(opts.provider) })
	end
	if opts.model then
		vim.list_extend(cmd, { "--model", opts.model })
	end
	if opts.effort then
		vim.list_extend(cmd, { "--config", "model_reasoning_effort=" .. opts.effort })
	end
end

return {
	executable = "codex",
	writable_dirs = { vim.env.CODEX_HOME or "~/.codex" },
	osc_status = true,
	untitled_sessions = true,
	skill = "$%s",
	headless = function(opts)
		local cmd = { "codex", "exec" }
		add_model(cmd, opts)
		if opts.skip_git_repo_check then
			table.insert(cmd, "--skip-git-repo-check")
		end
		if opts.sandbox then
			table.insert(cmd, "--dangerously-bypass-approvals-and-sandbox")
		else
			vim.list_extend(cmd, { "--sandbox", "workspace-write" })
			for _, dir in ipairs(opts.git_dirs or {}) do
				vim.list_extend(cmd, { "--add-dir", dir })
			end
			if opts.artifacts_dir then
				vim.list_extend(cmd, { "--add-dir", opts.artifacts_dir })
			end
		end
		table.insert(cmd, opts.prompt)
		return cmd
	end,
	builder = function(opts)
		local cmd = { "codex" }
		if opts.resume then
			table.insert(cmd, "resume")
		end
		if opts.sandbox then
			table.insert(cmd, "--dangerously-bypass-approvals-and-sandbox")
		end
		add_model(cmd, opts)
		if opts.resume then
			table.insert(cmd, opts.title or "--last")
		end
		if opts.prompt then
			table.insert(cmd, opts.prompt)
		end
		return cmd
	end,
}
