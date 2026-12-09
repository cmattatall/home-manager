local M = {}

function M.run(root, args, input, allow_failure)
	local argv = { "git", "--literal-pathspecs", "-C", root }
	vim.list_extend(argv, args)
	local result = vim.system(argv, { stdin = input, text = false }):wait(10000)
	if not allow_failure and result.code ~= 0 then
		error(vim.trim(result.stderr or "Git failed"))
	end
	return result.stdout or "", result.code
end

function M.root()
	return vim.trim(M.run(vim.fn.getcwd(), { "rev-parse", "--show-toplevel" }))
end

function M.reference(root)
	local branch, code = M.run(root, { "symbolic-ref", "--quiet", "--short", "HEAD" }, nil, true)
	if code == 0 then
		return vim.trim(branch)
	end
	return "@" .. vim.trim(M.run(root, { "rev-parse", "--short", "HEAD" }))
end

local function paths(root, args)
	return vim.split(M.run(root, args), "\0", { plain = true, trimempty = true })
end

local function blob(root, revision, path)
	local text, code = M.run(root, { "show", revision .. ":" .. path }, nil, true)
	if code ~= 0 then
		return "", false
	end
	return text, true
end

function M.is_local(ref)
	return ref == "index" or ref == "changes"
end

function M.is_live(comparison)
	return not comparison or M.is_local(comparison.base) or M.is_local(comparison.head)
end

function M.comparison(root, base, head)
	local function resolve(ref)
		if M.is_local(ref) then
			return ref
		end
		return vim.trim(M.run(root, { "rev-parse", "--verify", "--end-of-options", ref .. "^{commit}" }))
	end
	head = head or "HEAD"
	return { base = resolve(base), head = resolve(head), base_ref = base, head_ref = head }
end

function M.local_group(comparison)
	if comparison then
		if comparison.base == "index" and comparison.head == "changes" then
			return "unstaged"
		elseif comparison.base == "HEAD" and comparison.head == "index" then
			return "staged"
		end
	end
end

function M.endpoint_label(value, ref)
	if value == "index" then
		return "Index"
	elseif value == "changes" then
		return "Changes"
	end
	local label = value:sub(1, 12)
	if ref and not vim.startswith(value, ref) then
		label = label .. " (" .. ref .. ")"
	end
	return label
end

function M.comparison_label(comparison)
	local base = M.endpoint_label(comparison.base, comparison.base_ref)
	local head = M.endpoint_label(comparison.head, comparison.head_ref)
	local label = base .. " → " .. head
	return comparison.pr and ("PR #" .. comparison.pr.number .. " · " .. label) or label
end

function M.refs(root, lead)
	local output =
		M.run(root, { "for-each-ref", "--format=%(refname:short)", "refs/heads", "refs/remotes", "refs/tags" })
	local refs = vim.split(output, "\n", { trimempty = true })
	table.insert(refs, "HEAD")
	table.sort(refs)
	return vim.tbl_filter(function(ref)
		return vim.startswith(ref, lead)
	end, refs)
end

local function comparison_arguments(comparison)
	local base, head = comparison.base, comparison.head
	local args = {}
	if base == "changes" or (base == "index" and head ~= "changes") then
		base, head = head, base
		table.insert(args, "-R")
	end
	if head == "changes" then
		if base ~= "index" then
			table.insert(args, base)
		end
	elseif head == "index" then
		vim.list_extend(args, { "--cached", base })
	else
		vim.list_extend(args, { base, head })
	end
	return args
end

local function worktree(root, path)
	local file = root .. "/" .. path
	local stat = vim.uv.fs_lstat(file)
	if not stat then
		return "", false
	end
	assert(stat.type == "file", "Review currently supports regular files only: " .. path)
	assert(stat.size <= 2 * 1024 * 1024, "File exceeds the 2 MiB review limit: " .. path)
	local fd = assert(vim.uv.fs_open(file, "r", 0))
	local data = assert(vim.uv.fs_read(fd, stat.size, 0))
	assert(vim.uv.fs_close(fd))
	return data, true
end

local function endpoint_content(root, ref, path)
	if ref == "changes" then
		return worktree(root, path)
	end
	return blob(root, ref == "index" and "" or ref, path)
end

function M.has_conflicts(root)
	return #paths(root, { "diff", "--name-only", "--diff-filter=U", "-z" }) > 0
end

function M.entries(root, comparison)
	local local_group = M.local_group(comparison)
	if M.is_live(comparison) then
		assert(not M.has_conflicts(root), "Unresolved merge conflicts")
	end
	if comparison and not local_group then
		if comparison.base == comparison.head then
			return {}
		end
		local args = { "diff", "--name-status", "--find-renames", "-z" }
		vim.list_extend(args, comparison_arguments(comparison))
		table.insert(args, "--")
		local fields = paths(root, args)
		local statuses = {}
		local renames = {}
		local i = 1
		while i <= #fields do
			local status = fields[i]:sub(1, 1)
			local path = fields[i + 1]
			statuses[path] = status
			i = i + 2
			if status == "R" then
				local destination = fields[i]
				statuses[destination] = status
				renames[path] = { renamed_to = destination }
				renames[destination] = { renamed_from = path }
				i = i + 1
			end
		end
		if comparison.base == "changes" or comparison.head == "changes" then
			for _, path in ipairs(paths(root, { "ls-files", "--others", "--exclude-standard", "-z" })) do
				local old, old_exists = endpoint_content(root, comparison.base, path)
				local new, new_exists = endpoint_content(root, comparison.head, path)
				if old == new and old_exists == new_exists then
					statuses[path] = nil
				elseif not old_exists then
					statuses[path] = "A"
				elseif not new_exists then
					statuses[path] = "D"
				else
					statuses[path] = "M"
				end
			end
		end
		local names = vim.tbl_keys(statuses)
		table.sort(names)
		local result = {}
		for _, path in ipairs(names) do
			local rename = renames[path] or {}
			table.insert(result, {
				path = path,
				group = "branch",
				status = statuses[path],
				renamed_from = rename.renamed_from,
				renamed_to = rename.renamed_to,
				base = comparison.base,
				head = comparison.head,
				base_ref = comparison.base_ref,
				head_ref = comparison.head_ref,
			})
		end
		return result
	end
	local result = {}
	local groups = { "staged", "unstaged", "untracked" }
	if local_group == "staged" then
		groups = { "staged" }
	elseif local_group == "unstaged" then
		groups = { "unstaged", "untracked" }
	end
	for _, group in ipairs(groups) do
		local args = { "diff", "--name-status", "--find-renames", "-z" }
		if group == "staged" then
			table.insert(args, "--cached")
		elseif group == "untracked" then
			args = { "ls-files", "--others", "--exclude-standard", "-z" }
		end
		local fields = paths(root, args)
		local i = 1
		while i <= #fields do
			if group == "untracked" then
				table.insert(result, { path = fields[i], group = group, status = "U" })
				i = i + 1
			else
				local status = fields[i]:sub(1, 1)
				local path = fields[i + 1]
				i = i + 2
				if status == "R" then
					-- Both sides stay listed so S can stage each path on its own.
					local destination = fields[i]
					table.insert(result, { path = path, renamed_to = destination, group = group, status = status })
					table.insert(result, { path = destination, renamed_from = path, group = group, status = status })
					i = i + 1
				else
					table.insert(result, { path = path, group = group, status = status })
				end
			end
		end
	end
	return result
end

local function untracked_line_count(root, path, attribute)
	if attribute == "unset" then
		return 0
	end
	if attribute ~= "unspecified" and attribute ~= "set" then
		return nil
	end
	local file = root .. "/" .. path
	local stat = vim.uv.fs_lstat(file)
	if not stat or stat.type ~= "file" then
		return nil
	end
	local large_file = stat.size > 2 * 1024 * 1024
	local text
	if large_file then
		local fd = assert(vim.uv.fs_open(file, "r", 0))
		local prefix, err = vim.uv.fs_read(fd, 8000, 0)
		assert(vim.uv.fs_close(fd))
		text = assert(prefix, err)
	else
		text = worktree(root, path)
	end
	-- Git's automatic binary detection examines the first 8000 bytes.
	if attribute == "unspecified" and text:sub(1, 8000):find("\0", 1, true) then
		return 0
	end
	if large_file then
		return nil
	end
	local _, lines = text:gsub("\n", "")
	if #text > 0 and text:sub(-1) ~= "\n" then
		lines = lines + 1
	end
	return lines
end

function M.line_totals(root, entries, comparison)
	local totals = { added = 0, deleted = 0 }
	if comparison and M.is_live(comparison) and not M.local_group(comparison) then
		for _, entry in ipairs(entries) do
			-- A rename counts once, at its destination, as the diff from its source.
			if not entry.renamed_to then
				local old = endpoint_content(root, comparison.base, entry.renamed_from or entry.path)
				local new = endpoint_content(root, comparison.head, entry.path)
				if not old:find("\0", 1, true) and not new:find("\0", 1, true) then
					for _, hunk in ipairs(vim.diff(old, new, { result_type = "indices" })) do
						totals.added = totals.added + hunk[4]
						totals.deleted = totals.deleted + hunk[2]
					end
				end
			end
		end
		return totals
	end

	-- Detect renames like M.entries does, so a moved file counts only its edited lines.
	local function add_diff(revisions, untracked_path)
		local args = { "diff", "--no-ext-diff", "--no-textconv", "--find-renames", "--numstat", "-z" }
		if untracked_path then
			vim.list_extend(args, { "--no-index", "--", "/dev/null", root .. "/" .. untracked_path })
		else
			vim.list_extend(args, revisions)
			table.insert(args, "--")
		end
		local output, code = M.run(root, args, nil, untracked_path ~= nil)
		assert(code == 0 or code == 1, "Cannot count changed lines: " .. (untracked_path or root))
		local records = vim.split(output, "\0", { plain = true })
		local index = 1
		while index <= #records do
			local added, deleted, path = records[index]:match("^(%S+)\t(%S+)\t(.*)$")
			if tonumber(added) then
				totals.added = totals.added + tonumber(added)
				totals.deleted = totals.deleted + tonumber(deleted)
			end
			-- Renames and no-index records with different paths have two extra NUL-delimited fields.
			index = index + (path == "" and 3 or 1)
		end
	end

	local local_group = M.local_group(comparison)
	if local_group == "staged" then
		add_diff({ "--cached" })
	elseif local_group == "unstaged" then
		add_diff({})
	elseif comparison then
		add_diff({ comparison.base, comparison.head })
	else
		add_diff({ "--cached" })
		add_diff({})
	end
	local untracked = {}
	for _, entry in ipairs(entries) do
		if entry.group == "untracked" then
			table.insert(untracked, entry.path)
		end
	end
	if #untracked > 0 then
		local input = table.concat(untracked, "\0") .. "\0"
		local output = M.run(root, { "check-attr", "-z", "--stdin", "diff" }, input)
		local attributes = vim.split(output, "\0", { plain = true })
		for index = 1, #attributes - 1, 3 do
			local path, attribute = attributes[index], attributes[index + 2]
			local added = untracked_line_count(root, path, attribute)
			if added then
				totals.added = totals.added + added
			else
				add_diff({}, path)
			end
		end
	end
	return totals
end

function M.lines(text)
	local lines = vim.split(text, "\n", { plain = true })
	if lines[#lines] == "" then
		table.remove(lines)
	end
	return lines
end

function M.snapshot(root, entry, buffer_text)
	local old, new, patch
	if entry.group == "buffer" then
		-- Full editor text, not a claim that the whole file is a Git addition.
		new = buffer_text or worktree(root, entry.path):gsub("\r\n", "\n")
		old, patch = new, ""
	elseif entry.group == "untracked" then
		old = ""
		new = worktree(root, entry.path)
		patch = vim.diff(old, new, { result_type = "unified", ctxlen = 3 })
	else
		-- Both sides of a rename show the moved file's edits. The saved patch
		-- stays per path because S stages each side of a rename separately.
		local old_path = entry.renamed_from or entry.path
		local new_path = entry.renamed_to or entry.path
		if entry.group == "branch" then
			old = endpoint_content(root, entry.base, old_path)
			new = endpoint_content(root, entry.head, new_path)
		else
			old = blob(root, entry.group == "staged" and "HEAD" or "", old_path)
			new = entry.group == "staged" and blob(root, "", new_path) or worktree(root, new_path)
		end
		local args =
			{ "diff", "--no-ext-diff", "--no-textconv", "--no-renames", "--no-color", "--binary", "--unified=3" }
		if entry.group == "branch" then
			vim.list_extend(args, { entry.base, entry.head })
		elseif entry.group == "staged" then
			table.insert(args, "--cached")
		end
		vim.list_extend(args, { "--", entry.path })
		if entry.group == "branch" and M.is_live(entry) then
			patch = vim.diff(old, new, { result_type = "unified", ctxlen = 3 })
		else
			patch = M.run(root, args)
		end
	end
	assert(not old:find("\0", 1, true) and not new:find("\0", 1, true), "Binary files cannot be annotated")
	assert(#old <= 2 * 1024 * 1024 and #new <= 2 * 1024 * 1024, "File exceeds the 2 MiB review limit")
	local head = entry.group == "branch" and entry.head
		or vim.trim(M.run(root, { "rev-parse", "--verify", "HEAD" }, nil, true))
	local identity = { root, entry.group, entry.path, head, vim.fn.sha256(old), vim.fn.sha256(new), patch }
	if entry.base then
		table.insert(identity, entry.base)
	end
	local id = vim.fn.sha256(table.concat(identity, "\0"))
	return {
		id = id,
		path = entry.path,
		renamed_from = entry.renamed_from,
		renamed_to = entry.renamed_to,
		group = entry.group,
		base = entry.base,
		head = head,
		base_ref = entry.base_ref,
		head_ref = entry.head_ref,
		old = old,
		new = new,
		patch = patch,
	}
end

function M.buffer_snapshot(root, path, buf)
	local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), "\n")
	if vim.bo[buf].endofline then
		text = text .. "\n"
	end
	return M.snapshot(root, { group = "buffer", path = path }, text)
end

function M.validate(root, snapshot)
	assert(
		M.snapshot(root, snapshot).id == snapshot.id,
		"Reviewed content changed: " .. snapshot.path .. ". Refresh and review again; drafts are preserved."
	)
end

-- Use Git's own patch, preserving path quoting, context and missing-newline markers.
function M.hunks(patch)
	local header, hunks = {}, {}
	for line in (patch .. "\n"):gmatch("(.-)\n") do
		local a, ac, b, bc = line:match("^@@ %-(%d+),?(%d*) %+(%d+),?(%d*) @@")
		if a then
			table.insert(hunks, {
				old_start = tonumber(a),
				old_count = tonumber(ac) or 1,
				new_start = tonumber(b),
				new_count = tonumber(bc) or 1,
				lines = { line },
			})
		elseif #hunks > 0 then
			if line ~= "" then
				table.insert(hunks[#hunks].lines, line)
			end
		else
			table.insert(header, line)
		end
	end
	return header, hunks
end

local function highlighted_patch(snapshot, change)
	local ranges, body = {}, {}
	-- Earlier unselected edits can shift the worktree relative to the index.
	local index_range = snapshot.group == "staged" and change.modified or change.original
	for _, side in ipairs({
		{ text = snapshot.old, range = change.original, prefix = "-" },
		{ text = snapshot.new, range = change.modified, prefix = "+" },
	}) do
		local lines = M.lines(side.text)
		local finish = math.min(side.range.end_line, #lines + 1)
		local count = finish - side.range.start_line
		local start = count == 0 and index_range.start_line - 1 or index_range.start_line
		table.insert(ranges, string.format("%s%d,%d", side.prefix, start, count))
		for line = side.range.start_line, finish - 1 do
			table.insert(body, side.prefix .. lines[line])
			if line == #lines and side.text:sub(-1) ~= "\n" then
				table.insert(body, "\\ No newline at end of file")
			end
		end
	end
	local header = M.hunks(snapshot.patch)
	table.insert(header, "@@ " .. table.concat(ranges, " ") .. " @@")
	vim.list_extend(header, body)
	return table.concat(header, "\n") .. "\n"
end

function M.stage(root, snapshot, change)
	assert(not snapshot.base, "Staging is unavailable in base/commit comparisons; use :Review for staging")
	M.validate(root, snapshot)
	if snapshot.group == "untracked" then
		M.run(root, { "add", "--", snapshot.path })
		return
	end
	local patch = snapshot.patch
	if change then
		assert(not patch:find("\ndeleted file mode ", 1, true), "Deleted files must be staged or unstaged with S")
		local is_rename = snapshot.renamed_from or snapshot.renamed_to
		assert(not is_rename, "Renamed files must be staged or unstaged with S")
		patch = highlighted_patch(snapshot, change)
	end
	assert(patch ~= "", "No patch to stage")
	local args = { "apply", "--cached", "--whitespace=nowarn" }
	if change then
		table.insert(args, "--unidiff-zero")
	end
	if snapshot.group == "staged" then
		table.insert(args, "--reverse")
	end
	M.run(root, args, patch)
end

-- Reverse only the selected Git hunks, never replace a whole-file snapshot.
function M.revert(root, snapshot, side, first, last)
	assert(not snapshot.base, "Reverting is unavailable in base/commit comparisons; use :Review for reverting")
	assert(snapshot.group ~= "buffer", "Refresh to current Git changes before reverting")
	local is_rename = snapshot.renamed_from or snapshot.renamed_to
	assert(not is_rename, "Unstage the rename with S before reverting its hunks")
	M.validate(root, snapshot)
	local patch = snapshot.patch
	if snapshot.group == "untracked" then
		-- Git supplies correctly quoted paths and new-file metadata (including mode).
		local code
		patch, code = M.run(root, {
			"diff",
			"--no-ext-diff",
			"--no-textconv",
			"--no-color",
			"--binary",
			"--unified=3",
			"--no-index",
			"--",
			"/dev/null",
			snapshot.path,
		}, nil, true)
		assert(code == 1, "No text hunk to revert")
		-- The patch was read from disk, unlike tracked snapshots' saved patches.
		M.validate(root, snapshot)
	end
	local header, hunks = M.hunks(patch)
	-- A text-hunk action must not discard a separate executable-bit change.
	header = vim.tbl_filter(function(line)
		return not line:match("^old mode ") and not line:match("^new mode ")
	end, header)
	local chosen, parts = {}, { table.concat(header, "\n") }
	for _, hunk in ipairs(hunks) do
		local start = math.max(1, hunk[side .. "_start"])
		local finish = start + math.max(1, hunk[side .. "_count"]) - 1
		if first <= finish and (last or first) >= start then
			table.insert(chosen, hunk)
			table.insert(parts, table.concat(hunk.lines, "\n"))
		end
	end
	assert(#chosen > 0, "Move the cursor into a Git hunk to revert it")
	patch = table.concat(parts, "\n") .. "\n"
	local args = { "apply", "--reverse", "--whitespace=nowarn" }
	if snapshot.group == "staged" then
		assert(
			worktree(root, snapshot.path) == snapshot.new,
			"File has unstaged edits; unstage the hunk before reverting it"
		)
		-- Git's --index check also requires current cached file metadata.
		if not patch:find("\ndeleted file mode ", 1, true) then
			M.run(root, { "add", "--refresh", "--", snapshot.path })
		end
		table.insert(args, "--index")
	end
	M.run(root, args, patch)
	return chosen
end

return M
