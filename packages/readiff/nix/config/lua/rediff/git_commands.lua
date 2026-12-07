local M = {}
local api = vim.api
local history = require("rediff.history")
local git = require("rediff.git")
local review = require("rediff.review")
local stack = require("rediff.comparison_stack")

local function root()
	return review.state and review.state.root or git.root()
end

local function guarded(fn)
	local ok, err = pcall(fn)
	if not ok then
		vim.notify(tostring(err), vim.log.levels.ERROR)
	end
end

local function current_comparison()
	local s = review.state
	if s and s.comparison then
		return s.comparison
	end
	return { base = "index", head = "changes" }
end

local function compare(args)
	local action = args[1]
	local directory = root()
	local function open(comparison)
		guarded(function()
			assert(root() == directory, "Worktree changed. Choose the comparison again")
			if action == "branch-stack" then
				require("rediff.branch_stack").discover(
					directory,
					comparison.base_ref or comparison.base,
					comparison.head_ref or comparison.head
				)
			else
				stack.set(directory, { comparison })
			end
		end)
	end
	if #args == 1 or (action == "diff" and #args == 2) then
		local current = current_comparison()
		if action ~= "scope" and git.local_group(current) then
			current = git.comparison(directory, "HEAD")
		end
		local comparison = vim.deepcopy(current)
		if args[2] then
			comparison.base = git.comparison(directory, args[2]).base
			comparison.base_ref = args[2]
		end
		if not review.state then
			review.open(directory)
		end
		require("rediff.ref_picker").open(directory, {
			comparison = comparison,
			local_nodes = action ~= "branch-stack",
			on_select = open,
		})
		return
	end
	assert(
		(action == "diff" and #args == 3)
			or (action == "base" and #args == 2)
			or (action == "branch-stack" and (#args == 2 or #args == 3)),
		"Usage: git diff BASE TARGET | git base BASE|reset | git branch-stack BASE [TIP]"
	)
	if action == "base" and args[2] == "reset" then
		review.open(directory)
		return
	end
	local current = review.state and review.state.comparison
	local comparison = git.comparison(directory, args[2], args[3])
	if action == "base" and current and not git.local_group(current) then
		comparison.head, comparison.head_ref = current.head, current.head_ref
	end
	open(comparison)
end

local function scope()
	compare({ "scope" })
end

local function comparisons(args)
	local directory = root()
	if #args == 1 then
		if stack.choose(directory) then
			return
		end
		vim.ui.input({ prompt = "Stack refs (base to tip, space-separated): " }, function(input)
			if not input or vim.trim(input) == "" then
				return
			end
			guarded(function()
				assert(root() == directory, "Worktree changed. Choose the comparison again")
				local refs = vim.split(input, "%s+", { trimempty = true })
				local arguments = vim.list_extend({ "stack" }, refs)
				comparisons(arguments)
			end)
		end)
		return
	end
	assert(#args >= 3, "Usage: git stack REF REF ... (at least two refs)")
	local items = {}
	for index = 2, #args - 1 do
		table.insert(items, git.comparison(directory, args[index], args[index + 1]))
	end
	stack.set(directory, items)
end

local function details()
	local s = review.state
	assert(s and s.comparison, "Open a comparison with :git diff or :git base first")
	local comparison = s.comparison
	local index, count = stack.position(s.root, comparison)
	local live = git.is_live(comparison)
	local lines = {
		git.comparison_label(comparison),
		index and string.format("Comparison %d of %d", index, count) or "Comparison",
		"",
		"OLD  " .. (git.is_local(comparison.base) and git.endpoint_label(comparison.base) or comparison.base),
		"NEW  " .. (git.is_local(comparison.head) and git.endpoint_label(comparison.head) or comparison.head),
		"",
		"Checkout: " .. git.reference(s.root),
		"Worktree: " .. s.root,
		require("rediff.harness").statusline(s.root),
		"",
		live and "Local snapshots refresh as files and the index change."
			or comparison.pr and ":git pr-stack reloads comparisons from GitHub."
			or ":git refresh-refs resolves the input refs again.",
		"Notes and feedback remain shared within this worktree.",
	}
	if comparison.pr then
		local pr = comparison.pr
		vim.list_extend(lines, {
			"",
			pr.repository .. " · Stack #" .. pr.stack .. " · " .. pr.state,
			"PR #" .. pr.number .. " · " .. pr.title,
			pr.url,
		})
	end
	require("rediff.git_popup")
		.open("Comparison · OLD → NEW", "q/Esc close · :git up / :git down to navigate")
		.show(lines)
end

local actions = {
	base = {
		run = compare,
		arguments = true,
		usage = "base [BASE|reset]",
		description = "Change the comparison base, or reset to local Review",
	},
	diff = {
		run = compare,
		arguments = true,
		usage = "diff [BASE [TARGET]]",
		description = "Compare two Git refs",
		refs_key = "D",
	},
	stack = {
		run = comparisons,
		arguments = true,
		usage = "stack [REF REF ...]",
		description = "Choose or define a comparison stack",
		refs_key = "s",
	},
	scope = {
		run = scope,
		description = "Open Git refs to choose comparison endpoints",
		key = "g",
	},
	["local"] = {
		run = function()
			stack.set(root(), { { base = "index", head = "changes" } })
		end,
		description = "Reset to Index → Changes",
		refs_key = "l",
	},
	["pr-stack"] = {
		run = function()
			require("rediff.pr_stack").discover(root())
		end,
		description = "Discover GitHub PR stacks",
		refs_key = "S",
	},
	["branch-stack"] = {
		run = compare,
		arguments = true,
		usage = "branch-stack [BASE [TIP]]",
		description = "Discover stacked branches using Git ancestry",
	},
	up = {
		run = function()
			stack.move(root(), 1)
		end,
		description = "Move comparison toward newer snapshots",
		refs_key = "u",
	},
	down = {
		run = function()
			stack.move(root(), -1)
		end,
		description = "Move comparison toward older snapshots",
		refs_key = "d",
	},
	comparison = { run = details, description = "Show comparison refs, commits, and checkout", refs_key = "c" },
	["refresh-refs"] = {
		run = function()
			stack.refresh(root())
		end,
		description = "Resolve current comparison refs again",
	},
	blame = { run = history.blame, description = "Browse blame for every source line" },
	["blame-line"] = {
		run = function()
			history.blame_line(false)
		end,
		description = "Show this line's author, date and commit",
	},
	["blame-toggle"] = { run = history.toggle_inline, description = "Toggle inline blame" },
	toggle = { run = history.toggle_inline, description = "Toggle inline blame" },
	["copy-link"] = { run = history.copy_link, description = "Copy a permalink to this line" },
	pr = {
		run = function()
			history.blame_line(true)
		end,
		description = "Show this line's associated GitHub PR links",
	},
}

local function help()
	local lines = {
		"Commands · :git · Tab completes actions · scripts use :Git",
	}
	for _, name in ipairs(vim.fn.sort(vim.tbl_keys(actions))) do
		local action = actions[name]
		table.insert(lines, "  " .. (action.usage or name) .. "  · " .. action.description)
	end
	vim.list_extend(lines, {
		"  :gd BASE TARGET        Typed shortcut for :git diff BASE TARGET",
		"",
		"Configured shortcuts · Normal mode",
	})
	local shortcuts = {}
	for _, mapping in ipairs(api.nvim_get_keymap("n")) do
		local action = (mapping.rhs or ""):match("^<Cmd>Git (.-)<CR>$")
		if actions[action] then
			shortcuts[#shortcuts + 1] = "  " .. mapping.lhs:gsub(" ", "<Space>") .. "  →  " .. action
		end
	end
	table.sort(shortcuts)
	vim.list_extend(lines, #shortcuts > 0 and shortcuts or { "  No shortcuts configured" })
	vim.list_extend(lines, { "", "Git refs shortcuts · Normal mode" })
	for _, name in ipairs(vim.fn.sort(vim.tbl_keys(actions))) do
		local action = actions[name]
		if action.refs_key then
			table.insert(lines, "  " .. action.refs_key .. "  →  " .. name)
		end
	end
	vim.list_extend(lines, {
		"",
		"Right-click menu · source lines",
		"  Git: Copy permalink  Copy the clicked line's commit-pinned URL",
		"  Git: Open PR         Show the clicked line's PR links",
		"  Git: blame           Show the clicked line's author, date and commit",
		"",
		"Shortcuts inside Git windows",
		"  p               Show PR links in line/full-file blame",
		"  Enter           Return to the selected source line in full-file blame",
		"  y               Yank the current line's URL to the unnamed register",
		"  Modifier-click  Open a link locally (usually Cmd-click on macOS)",
		"  q / Esc         Close the focused popup",
		"  j / k, Ctrl-f / Ctrl-b, /   Scroll, page and search",
		"",
		"Blame uses unsaved file contents or the focused Review snapshot.",
		"PR lookups require gh auth login on the machine running Neovim.",
	})
	require("rediff.git_popup").open("Git · help · Ctrl-f/Ctrl-b page · q/Esc close", "/ search").show(lines)
end

actions.help = { run = help, description = "Git commands and shortcuts" }

local function execute(args)
	local name = args[1] or "help"
	local action = assert(actions[name], "Unknown Git action. Use :git help or Tab to complete")
	if action.arguments then
		return action.run(args)
	end
	assert(#args <= 1, "Usage: git " .. name)
	action.run()
end

function M.palette()
	local s = review.active()
	local header = s and s.comparison and ("Comparing " .. git.comparison_label(s.comparison)) or "Commands"
	require("fzf-lua").commands({
		header = header,
		winopts = { backdrop = false },
		flatten = {
			Git = function()
				local rows = {}
				for _, name in ipairs(vim.fn.sort(vim.tbl_keys(actions))) do
					local action = actions[name]
					local key = action.key and (" [Space " .. action.key .. "]") or ""
					if action.refs_key then
						key = " [" .. action.refs_key .. " in Git refs]"
					end
					table.insert(rows, name .. "  · " .. action.description .. key)
				end
				return rows
			end,
		},
		actions = {
			["enter"] = function(selected, opts)
				local action = selected[1] and selected[1]:match("^Git (%S+)")
				if action and actions[action] then
					guarded(function()
						execute({ action })
					end)
				else
					require("fzf-lua.actions").ex_run(selected, opts)
				end
			end,
		},
	})
end

function M.setup()
	_G.RediffGitRefs = function(lead)
		local ok, refs = pcall(function()
			return git.refs(root(), lead)
		end)
		return ok and refs or {}
	end
	api.nvim_create_user_command("Git", function(opts)
		guarded(function()
			execute(opts.fargs)
		end)
	end, {
		nargs = "*",
		desc = "Git comparisons, blame, and GitHub links",
		complete = function(lead, line, position)
			if line:sub(1, position):match("^%s*Git%s+%S*$") then
				return vim.tbl_filter(function(action)
					return vim.startswith(action, lead)
				end, vim.fn.sort(vim.tbl_keys(actions)))
			end
			local action = line:match("^%s*Git%s+(%S+)%s")
			if action == "diff" or action == "base" or action == "stack" or action == "branch-stack" then
				local refs = _G.RediffGitRefs(lead)
				if action == "base" and vim.startswith("reset", lead) and not vim.tbl_contains(refs, "reset") then
					table.insert(refs, 1, "reset")
				end
				return refs
			end
			return {}
		end,
	})
	vim.cmd([[cnoreabbrev <expr> git getcmdtype() == ':' && getcmdline() == 'git' && getcmdpos() == 4 ? 'Git' : 'git']])
	vim.cmd(
		[[cnoreabbrev <expr> gd getcmdtype() == ':' && getcmdline() == 'gd' && getcmdpos() == 3 ? 'Git diff' : 'gd']]
	)
	for name, action in pairs(actions) do
		if action.key then
			vim.keymap.set("n", "<leader>" .. action.key, "<Cmd>Git " .. name .. "<CR>", {
				desc = action.description,
				nowait = true,
			})
		end
	end
	api.nvim_create_autocmd("FileType", {
		pattern = "rediff-ref-*",
		callback = function(event)
			for name, action in pairs(actions) do
				if action.refs_key then
					vim.keymap.set("n", action.refs_key, "<Cmd>Git " .. name .. "<CR>", {
						buffer = event.buf,
						desc = action.description,
						nowait = true,
					})
				end
			end
		end,
	})
end

return M
