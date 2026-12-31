local MiniTest = require("mini.test")

local repo = vim.uv.cwd()
local initial = "local first = 1\n\nlocal middle = 2\n\nlocal last = 3\n"
local unformatted = "local first   = 10\n\nlocal middle = 2\n\nlocal last = 3\n"
local formatted = "local first = 10\n\nlocal middle = 2\n\nlocal last = 3\n"

local directory, root

local function run(cmd, opts)
	return vim.system(cmd, vim.tbl_extend("force", { cwd = root }, opts or {})):wait()
end

local function git(...)
	local result = run({ "git", ... })
	assert(result.code == 0, result.stderr)
	return result.stdout
end

local function write(path, contents)
	path = vim.fs.joinpath(root, path)
	vim.fn.mkdir(vim.fs.dirname(path), "p")
	assert(vim.fn.writefile(vim.split(contents, "\n"), path, "b") == 0)
end

local function read(path)
	return vim.fn.readblob(vim.fs.joinpath(root, path))
end

local function path_without_stylua()
	local bin = directory .. "/bin"
	vim.fn.mkdir(bin)
	for _, tool in ipairs({ "bash", "env", "git", "mktemp", "rm" }) do
		assert(vim.uv.fs_symlink(vim.fn.exepath(tool), bin .. "/" .. tool))
	end
	return { PATH = bin }
end

local function inherited_environment() end

local T = MiniTest.new_set({
	hooks = {
		pre_case = function()
			if vim.fn.executable("stylua") == 0 then
				MiniTest.skip("stylua is not installed")
			end
			directory = assert(vim.uv.fs_mkdtemp((vim.env.TMPDIR or "/tmp") .. "/format-staged.XXXXXX"))
			root = directory .. "/main"
			for _, file in ipairs({ ".githooks/pre-commit", "scripts/format-staged" }) do
				vim.fn.mkdir(vim.fs.dirname(root .. "/" .. file), "p")
				assert(vim.uv.fs_copyfile(repo .. "/" .. file, root .. "/" .. file))
			end
			write("scripts/test", '#!/bin/sh\ncat a.lua >>"$(git rev-parse --git-common-dir)/tested"\n')
			assert(vim.uv.fs_chmod(root .. "/scripts/test", tonumber("755", 8)))
			write("a.lua", initial)
			git("init", "-q")
			git("config", "user.name", "Test")
			git("config", "user.email", "test@example.com")
			git("config", "core.hooksPath", ".githooks")
			git("add", "-A")
			git("commit", "-q", "--no-verify", "-m", "initial")
		end,
		post_case = function()
			if directory then
				vim.fs.rm(directory, { recursive = true })
			end
		end,
	},
})

T["commits formatted contents"] = MiniTest.new_set({
	parametrize = {
		{ { "commit", "-m", "change" }, true },
		{ { "commit", "--amend", "-m", "change" }, true },
		{ { "commit", "-a", "-m", "change" }, false },
		{ { "commit", "-m", "change", "a.lua" }, false },
		{ { "commit", "-m", "change", "a.lua" }, true },
		{ { "commit", "-m", "change", "-i", "a.lua" }, false },
	},
})

T["commits formatted contents"]["and leaves the index and working tree clean"] = function(command, staged)
	write("a.lua", unformatted)
	if staged then
		git("add", "a.lua")
	end
	git(unpack(command))
	assert.same(git("show", "HEAD:a.lua"), formatted)
	assert.same(read("a.lua"), formatted)
	assert.same(git("status", "--porcelain"), "")
	assert.same(read(".git/tested"), formatted)
end

T["works in a linked worktree"] = function()
	git("worktree", "add", "-q", "../linked")
	root = directory .. "/linked"
	write("a.lua", unformatted)
	git("commit", "-m", "change", "a.lua")
	assert.same(git("show", "HEAD:a.lua"), formatted)
	assert.same(git("status", "--porcelain"), "")
end

T["leaves files outside the commit alone"] = function()
	write("b.lua", unformatted)
	git("add", "b.lua")
	write("c.lua", unformatted)
	write("a.lua", unformatted)
	git("commit", "-m", "change", "a.lua")
	assert.same(git("status", "--porcelain"), "A  b.lua\n?? c.lua\n")
	assert.same(git("show", ":b.lua"), unformatted)
	assert.same(read("b.lua"), unformatted)
	assert.same(read("c.lua"), unformatted)
end

T["keeps unstaged edits uncommitted and formats around them"] = function()
	write("a.lua", unformatted)
	git("add", "a.lua")
	write("a.lua", (unformatted:gsub("last = 3", "last   = 30")))
	git("commit", "-m", "change")
	assert.same(git("show", "HEAD:a.lua"), formatted)
	assert.same(git("show", ":a.lua"), formatted)
	assert.same(read("a.lua"), (formatted:gsub("last = 3", "last   = 30")))
end

T["keeps the working tree file when unstaged edits overlap the formatting"] = function()
	write("a.lua", unformatted)
	git("add", "a.lua")
	local edited = unformatted:gsub("10", "100")
	write("a.lua", edited)
	local result = run({ "git", "commit", "-m", "change" })
	assert.same(result.code, 0)
	assert(result.stderr:find("Unstaged changes overlap the formatting, so a.lua is left", 1, true), result.stderr)
	assert.same(git("show", "HEAD:a.lua"), formatted)
	assert.same(read("a.lua"), edited)
end

T["handles added, renamed, deleted, executable and linked files"] = function()
	write("old.lua", initial)
	write("deleted.lua", initial)
	git("add", "-A")
	git("commit", "-q", "--no-verify", "-m", "files")
	git("rm", "-q", "deleted.lua")
	git("mv", "old.lua", "renamed.lua")
	write("renamed.lua", unformatted)
	write("dir name/new file.lua", unformatted)
	assert(vim.uv.fs_chmod(root .. "/dir name/new file.lua", tonumber("755", 8)))
	write("target.txt", unformatted)
	assert(vim.uv.fs_symlink("target.txt", root .. "/link.lua"))
	write("gone.lua", unformatted)
	git("add", "-A")
	assert(vim.uv.fs_unlink(root .. "/gone.lua"))
	git("commit", "-m", "change")
	for _, path in ipairs({ "renamed.lua", "dir name/new file.lua", "gone.lua" }) do
		assert.same(git("show", "HEAD:" .. path), formatted)
	end
	assert.same(git("ls-tree", "--format=%(objectmode)", "HEAD", "dir name/new file.lua"), "100755\n")
	assert.same(git("ls-tree", "--format=%(objectmode)", "HEAD", "link.lua"), "120000\n")
	assert.same(read("target.txt"), unformatted)
	assert.same(git("status", "--porcelain"), " D gone.lua\n")
end

T["rejects the commit and changes nothing"] = MiniTest.new_set({
	parametrize = {
		{ path_without_stylua, "stylua is not installed" },
		{ inherited_environment, "stylua could not format the staged contents of b.lua" },
	},
})

T["rejects the commit and changes nothing"]["when stylua cannot format"] = function(environment, message)
	local unparsable = "local = 1\n"
	write("a.lua", unformatted)
	write("b.lua", unparsable)
	git("add", "-A")
	local before = { git("rev-parse", "HEAD"), git("ls-files", "--stage") }
	local result = run({ "git", "commit", "-m", "change" }, { env = environment() })
	assert(result.code ~= 0)
	assert(result.stderr:find(message, 1, true), result.stderr)
	assert.same({ git("rev-parse", "HEAD"), git("ls-files", "--stage") }, before)
	assert.same(read("a.lua"), unformatted)
	assert.same(read("b.lua"), unparsable)
end

T["rejects a path commit with an alternate index and changes nothing"] = function()
	local alternate = directory .. "/index"
	assert(vim.uv.fs_copyfile(root .. "/.git/index", alternate))
	write("a.lua", unformatted)
	local before = { git("ls-files", "--stage"), vim.fn.readblob(alternate) }
	local result = run({ "git", "commit", "-m", "change", "a.lua" }, { env = { GIT_INDEX_FILE = alternate } })
	assert.same(result.code, 1)
	assert(result.stderr:find("uses an alternate GIT_INDEX_FILE", 1, true), result.stderr)
	assert.same({ git("ls-files", "--stage"), vim.fn.readblob(alternate) }, before)
	assert.same(git("rev-list", "--count", "HEAD"), "1\n")
	assert.same(read("a.lua"), unformatted)
	git("add", "a.lua")
end

T["rejects a commit that formatting leaves empty"] = MiniTest.new_set({
	parametrize = {
		{ {}, 1, "1\n" },
		{ { "--amend" }, 0, "1\n" },
		{ { "--allow-empty" }, 0, "2\n" },
	},
})

T["rejects a commit that formatting leaves empty"]["until an amend or an intentionally empty commit is run again"] = function(
	options,
	retry_code,
	retry_count
)
	write("a.lua", (initial:gsub("first =", "first   =")))
	local command = vim.list_extend({ "git", "commit", "-a", "-m", "change" }, options)
	local head = git("rev-parse", "HEAD")
	local result = run(command)
	assert.same(result.code, 1)
	assert(result.stderr:find("The staged contents match HEAD after formatting", 1, true), result.stderr)
	assert.same(git("rev-parse", "HEAD"), head)
	assert.same(git("status", "--porcelain"), "")
	assert.same(run(command).code, retry_code)
	assert.same(git("rev-list", "--count", "HEAD"), retry_count)
end

T["concludes a merge that formatting makes equal to HEAD"] = function()
	git("switch", "-q", "-c", "other")
	write("a.lua", (initial:gsub("first = 1", "first = 20")))
	git("commit", "-a", "-m", "other")
	git("switch", "-q", "-")
	write("a.lua", formatted)
	git("commit", "-a", "-m", "ours")
	assert(run({ "git", "merge", "--no-ff", "other" }).code ~= 0)
	write("a.lua", unformatted)
	git("commit", "-a", "-m", "merge")
	assert.same(#vim.split(vim.trim(git("show", "-s", "--format=%P", "HEAD")), " "), 2)
	assert.same(git("show", "HEAD:a.lua"), formatted)
	assert.same(git("status", "--porcelain"), "")
end

T["needs no stylua without staged Lua files"] = function()
	write("a.lua", unformatted)
	write("notes.md", "notes\n")
	git("add", "notes.md")
	local result = run({ "scripts/format-staged" }, { env = path_without_stylua() })
	assert.same({ result.code, result.stdout, result.stderr }, { 0, "", "" })
	assert.same(read("a.lua"), unformatted)
end

return T
