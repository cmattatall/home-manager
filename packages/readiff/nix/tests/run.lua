local tests = vim.fn.fnamemodify(debug.getinfo(1, "S").source:sub(2), ":p:h")
local git = require("rediff.git")
local review = require("rediff.review")
local feedback = require("rediff.feedback")
local selection = require("rediff.selection")
local root, baseline, changed, run = dofile(tests .. "/fixture.lua").create()
local assertions = 0

local function equal(expected, actual, label)
	assertions = assertions + 1
	assert(
		vim.deep_equal(expected, actual),
		label .. "\nexpected: " .. vim.inspect(expected) .. "\nactual: " .. vim.inspect(actual)
	)
end

local function fails(fn, message)
	local ok, err = pcall(fn)
	assertions = assertions + 1
	assert(
		not ok and tostring(err):find(message, 1, true),
		"Expected failure containing " .. message .. ": " .. tostring(err)
	)
end

local function anchor(side, line)
	local s = review.state
	return {
		file = s.current.path,
		side = side,
		snapshot_id = s.current.id,
		selection = selection.line(side == "old" and s.old_buf or s.new_buf, line),
	}
end

local function keys(input)
	vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(input, true, false, true), "xt", false)
	vim.wait(10) -- Run scheduled window-close cleanup as the interactive loop does.
end

local function test()
	equal(0x191724, vim.api.nvim_get_hl(0, { name = "Normal" }).bg, "Rose Pine main background matches the local theme")
	equal(0xe0def4, vim.api.nvim_get_hl(0, { name = "Normal" }).fg, "Rose Pine main foreground matches the local theme")
	vim.cmd("cd " .. vim.fn.fnameescape(root))
	vim.cmd("edit auth.lua")
	local original_buf = vim.api.nvim_get_current_buf()
	local original_tab = vim.api.nvim_get_current_tabpage()
	local index_before = run({ "write-tree" })
	local layout = vim.fn.winlayout()
	keys("?")
	equal("rediff.txt", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"), "Bare help opens editor guide")
	equal("editor", vim.api.nvim_win_get_config(0).relative, "Help opens as an overlay")
	equal(layout, vim.fn.winlayout(), "Help leaves underlying splits unchanged")
	local guide = table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), "\n")
	for name in pairs(vim.api.nvim_get_commands({ builtin = false })) do
		if
			name:match("^Review")
			or vim.list_contains(
				{ "Harness", "WriteFeedback", "Explorer", "FocusDiff", "Files", "Search", "Commands", "Annotations" },
				name
			)
		then
			equal(true, guide:find(":" .. name .. "%f[%W]") ~= nil, "Help documents command " .. name)
		end
	end
	for _, subcommand in ipairs(vim.fn.getcompletion("Harness ", "cmdline")) do
		equal(true, guide:find(":Harness " .. subcommand, 1, true) ~= nil, "Help documents Harness " .. subcommand)
	end
	for tag in guide:gmatch("|(rediff[%w%-]*)|") do
		vim.cmd("help " .. tag)
		equal("rediff.txt", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"), "Help link resolves: " .. tag)
	end
	for _, tag in ipairs({ "rediff", "rediff-commands" }) do
		vim.cmd("help " .. tag)
		equal("rediff.txt", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"), "Branded help resolves: " .. tag)
	end
	vim.cmd("help motion")
	equal(1, vim.api.nvim_buf_get_name(0):find(vim.env.VIMRUNTIME, 1, true), "Native help topics remain available")
	vim.cmd("help rediff-harness")
	equal("rediff.txt", vim.fn.fnamemodify(vim.api.nvim_buf_get_name(0), ":t"), "Editor help tags resolve")
	keys("q")
	equal(original_buf, vim.api.nvim_get_current_buf(), "q dismisses help to the original buffer")
	keys("A?<Esc>")
	equal("local M = {}?", vim.api.nvim_get_current_line(), "Insert-mode question mark remains literal")
	keys("u")
	require("rediff.navigation").explorer()
	local tree_win = vim.api.nvim_get_current_win()
	equal("neo-tree", vim.bo.filetype, "Filesystem explorer is focused")
	keys("?")
	equal("editor", vim.api.nvim_win_get_config(0).relative, "Explorer question mark opens the same overlay")
	keys("?")
	equal(tree_win, vim.api.nvim_get_current_win(), "Question mark closes help back to explorer")
	local tree_manager = require("neo-tree.sources.manager")
	tree_manager.refresh("filesystem")
	tree_manager.refresh("filesystem")
	vim.cmd("Neotree close")
	vim.wait(250) -- Cross Neo-tree's debounce interval so queued refreshes can finish.
	equal(layout, vim.fn.winlayout(), "Queued refreshes preserve the workspace after the explorer closes")
	require("rediff.navigation").explorer()
	equal("neo-tree", vim.bo.filetype, "The explorer can be opened again after a queued refresh")
	vim.cmd("Neotree close")
	review.open()
	local s = review.state
	equal(s.tree_win, vim.api.nvim_get_current_win(), "Review opens focused on the file tree")
	for _, win in ipairs({ s.tree_win, s.old_win, s.new_win }) do
		vim.api.nvim_set_current_win(win)
		local before = vim.fn.winlayout()
		keys("?")
		equal("editor", vim.api.nvim_win_get_config(0).relative, "Question mark opens help from each Review pane")
		equal(before, vim.fn.winlayout(), "Question mark preserves Review splits")
		keys("?")
		equal(win, vim.api.nvim_get_current_win(), "Help dismissal restores its invoking pane")
	end
	equal(1, vim.fn.executable("rediff-harness"), "Nix launcher includes its receiver on PATH")
	equal("auth.lua", s.current.path, "First changed file")
	equal(false, vim.bo[s.new_buf].modifiable, "Review code is protected")
	equal("acwrite", vim.bo[s.new_buf].buftype, "Review write is virtual")
	equal(true, vim.bo[original_buf].modifiable, "Ordinary file remains editable")
	equal("", vim.bo[original_buf].buftype, "Ordinary file retains file semantics")
	equal(baseline, vim.api.nvim_buf_get_lines(s.old_buf, 0, -1, false), "Old pane is index")
	equal(changed, vim.api.nvim_buf_get_lines(s.new_buf, 0, -1, false), "New pane is disk snapshot")
	local function sidebar()
		return vim.list_extend(
			vim.api.nvim_buf_get_lines(s.tree_header_buf, 0, -1, false),
			vim.api.nvim_buf_get_lines(s.tree_buf, 0, -1, false)
		)
	end
	keys(" e")
	equal(s.tree_win, vim.api.nvim_get_current_win(), "Space e focuses Review explorer")
	vim.api.nvim_win_set_cursor(s.tree_win, { 1, 0 })
	keys("<Tab>")
	equal(s.new_win, vim.api.nvim_get_current_win(), "Tab returns to diff")
	for _, command in ipairs({ "ReviewMark", "ReviewUnreviewed" }) do
		equal(0, vim.fn.exists(":" .. command), "Removed command is unavailable: " .. command)
	end
	for _, buf in ipairs({ s.tree_buf, s.old_buf, s.new_buf }) do
		vim.api.nvim_buf_call(buf, function()
			for _, key in ipairs({ "<leader>m", "<leader>u" }) do
				equal("", vim.fn.maparg(key, "n"), "No reviewed-state mapping: " .. key)
			end
		end)
	end
	local fzf = require("fzf-lua")
	local exec, items, opts = fzf.fzf_exec
	fzf.fzf_exec = function(values, options)
		items, opts = values, options
	end
	local navigation = require("rediff.navigation")
	navigation.files()
	equal(3, #items, "Changed-file picker includes every Git entry")
	local matched = vim.system({ "fzf", "--filter", "plnmd" }, { stdin = table.concat(items, "\n"), text = true })
		:wait()
	equal(0, matched.code, "File picker supports non-contiguous fuzzy matching")
	opts.actions.enter({ vim.trim(matched.stdout) })
	equal("plan.md", s.current.path, "File choice loads Review snapshot instead of editing disk buffer")
	equal(false, vim.bo[s.new_buf].modifiable, "Picker preserves source protection")
	navigation.text()
	local found
	for _, item in ipairs(items) do
		if item:find("removed.lua:2 (old)", 1, true) then
			found = item
		end
	end
	assert(found, "Text search includes deleted old-side lines")
	opts.actions.enter({ found })
	equal("removed.lua", s.current.path, "Text selection crosses files")
	equal(s.old_win, vim.api.nvim_get_current_win(), "Text selection focuses the correct side")
	equal(2, vim.api.nvim_win_get_cursor(0)[1], "Text selection uses exact source line")
	review.show(1)
	navigation.text()
	local stale_choice = opts.actions.enter
	local stale_line
	for _, item in ipairs(items) do
		if item:find("auth.lua:5 (new)", 1, true) then
			stale_line = item
		end
	end
	local notify, warning = vim.notify
	vim.notify = function(message)
		warning = message
	end
	vim.fn.writefile({ "changed while picker open" }, root .. "/auth.lua")
	stale_choice({ assert(stale_line) })
	equal(true, warning:find("Reviewed content changed", 1, true) ~= nil, "Stale search results rejected")
	equal(changed, vim.api.nvim_buf_get_lines(s.new_buf, 0, -1, false), "Stale picker leaves displayed snapshot intact")
	vim.fn.writefile(changed, root .. "/auth.lua")
	vim.notify, fzf.fzf_exec = notify, exec
	equal(true, vim.list_contains(sidebar(), " ▾ STAGED (0)"), "Empty staged section stays visible")
	equal(true, vim.list_contains(sidebar(), " ▾ UNSTAGED (3)"), "Unstaged count includes untracked files")
	equal(false, table.concat(sidebar(), "\n"):find("UNTRACKED", 1, true) ~= nil, "No separate untracked section")
	equal(true, vim.list_contains(sidebar(), " U plan.md"), "Untracked files have a U badge")
	equal({
		" +4  −4",
		" 3 files",
		" Order by: Review priority",
		" (change: o)",
		" ▾ STAGED (0)",
		"   (none)",
		"",
		" ▾ UNSTAGED (3)",
		" M auth.lua",
		" D removed.lua",
		" U plan.md",
		"",
	}, sidebar(), "Sidebar shows Git groups and change counts")
	local headers = vim.api.nvim_buf_get_extmarks(
		s.tree_buf,
		vim.api.nvim_get_namespaces()["rediff.tree"],
		0,
		-1,
		{ details = true }
	)
	headers = vim.tbl_filter(function(mark)
		return mark[4].line_hl_group ~= nil
	end, headers)
	equal("ReviewStaged", headers[1][4].line_hl_group, "Staged header has its own full-row color")
	equal("ReviewUnstaged", headers[2][4].line_hl_group, "Unstaged header has a distinct full-row color")
	equal(5, vim.api.nvim_win_get_cursor(s.new_win)[1], "Opening a file targets its first hunk")
	vim.api.nvim_set_current_win(s.tree_win)
	equal(1, vim.fn.maparg("]", "n", false, true).nowait, "Bare bracket does not wait for longer mappings")
	keys("]")
	equal(17, vim.api.nvim_win_get_cursor(s.new_win)[1], "Sidebar next hunk targets the second change")
	equal(s.tree_win, vim.api.nvim_get_current_win(), "Hunk navigation retains sidebar focus")
	local markers = vim.api.nvim_buf_get_extmarks(
		s.new_buf,
		vim.api.nvim_get_namespaces()["rediff.hunk"],
		0,
		-1,
		{ details = true }
	)
	equal(16, markers[1][2], "Selected hunk marker follows cursor even with sidebar focused")
	equal("▶ ", markers[1][4].sign_text, "Selected hunk has a visible gutter arrow")
	keys("]")
	equal("removed.lua", s.current.path, "Next hunk crosses file boundary")
	equal(1, vim.api.nvim_win_get_cursor(s.new_win)[1], "Deleted file clamps the empty side to line one")
	equal(1, vim.api.nvim_win_get_cursor(s.old_win)[1], "Deleted file targets removed source lines")
	keys("]")
	equal("plan.md", s.current.path, "Untracked hunks belong to the unstaged cycle")
	keys("]")
	equal("auth.lua", s.current.path, "Final unstaged hunk wraps to the first file")
	equal(5, vim.api.nvim_win_get_cursor(s.new_win)[1], "Forward wrap selects the first hunk")
	keys("[")
	equal("plan.md", s.current.path, "Backward wrap selects the final unstaged file")
	keys("3[")
	equal("auth.lua", s.current.path, "Counted backwards navigation crosses files")
	equal(5, vim.api.nvim_win_get_cursor(s.new_win)[1], "Counted navigation returns to first hunk")
	keys("[")
	equal("plan.md", s.current.path, "First hunk wraps within the group")
	keys("]")
	vim.api.nvim_set_current_win(s.old_win)
	keys("]")
	equal(17, vim.api.nvim_win_get_cursor(s.old_win)[1], "Old side navigates original coordinates")
	equal(s.old_win, vim.api.nvim_get_current_win(), "Old side retains focus")
	keys("[")
	vim.api.nvim_set_current_win(s.new_win)
	local comment = review.add_comment(anchor("new", 5), "Reject missing tokens; this grants access.")
	vim.cmd.write()
	local path = s.last_submission
	local payload = feedback.read(path)
	equal(comment.text, payload.comments[1].text, "Feedback serialized")
	equal("current", payload.snapshot_status[s.current.id], "Submission records current context")
	equal({ "    return true" }, payload.comments[1].selection.text, "Exact source context")
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "Feedback write leaves source unchanged")
	equal(index_before, run({ "write-tree" }), "Feedback write leaves index unchanged")
	equal(path, review.submit(), "Repeated write reuses batch")
	vim.cmd("write!")
	equal(path, s.last_submission, "Bang still submits feedback")
	local escape = root .. "/must-not-exist"
	fails(function()
		vim.cmd("write " .. escape)
	end, "Review buffers do not write files")
	fails(function()
		vim.cmd("1write " .. escape)
	end, "Review buffers do not write files")
	fails(function()
		vim.cmd("write >> " .. escape)
	end, "Review buffers do not write files")
	equal(0, vim.fn.filereadable(escape), "Alternate writes do not create files")
	fails(function()
		vim.api.nvim_buf_set_lines(s.new_buf, 0, 1, false, { "bad" })
	end, "modifiable")

	-- Actually exercise i -> composer -> :w; do not just call the serializer.
	vim.api.nvim_win_set_cursor(s.new_win, { 7, 0 })
	keys("iCheck the expiry boundary too.<Esc>")
	assert(s.composer, "i opens a comment composer")
	for _, mode in ipairs({ "n", "i" }) do
		equal(false, vim.fn.maparg("<C-s>", mode, false, true).buffer == 1, "No custom Ctrl-s mapping in " .. mode)
	end
	local composer = s.composer
	local written = s.last_submission
	layout = vim.fn.winlayout()
	keys("?")
	equal("help", vim.bo.buftype, "Help opens from annotation")
	equal("editor", vim.api.nvim_win_get_config(0).relative, "Review help is also an overlay")
	equal(layout, vim.fn.winlayout(), "Review layout is unchanged behind help")
	equal(written, s.last_submission, "Opening help does not submit feedback")
	keys("<Esc>")
	equal(composer, vim.api.nvim_get_current_buf(), "Esc returns to the annotation")
	keys(":w<CR>")
	equal(2, #s.comments, "Writing composer saves its comment locally")
	equal(path, s.last_submission, "Annotation write does not submit a batch")
	equal(nil, s.composer, "Writing closes the annotation")
	equal(s.new_win, vim.api.nvim_get_current_win(), "Write returns focus to the source pane")
	equal(5, #vim.api.nvim_tabpage_list_wins(0), "Write leaves files, source panes, and headers open")
	equal("Check the expiry boundary too.", s.comments[2].text, "Write saves the annotation in this editor session")
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "Composer never modifies source")
	equal(index_before, run({ "write-tree" }), "Writing composer never stages source")
	keys("i<Esc>:wq<CR>")
	equal(nil, s.composer, "Native wq closes the reopened annotation")
	equal(2, #s.comments, "Editing an existing note does not duplicate it")
	equal(5, #vim.api.nvim_tabpage_list_wins(0), "Deferred close after wq preserves files, source panes, and headers")
	equal(written, s.last_submission, "Annotation wq never submits")

	-- Source edit commands continue as native operators inside the annotation.
	keys("cwVerify<Esc>")
	equal(
		{ "Verify" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"cw starts a fresh annotation and consumes its motion instead of inserting w"
	)
	keys("oRemove this line<Esc>dd")
	equal({ "Verify" }, vim.api.nvim_buf_get_lines(s.composer, 0, -1, false), "o and dd edit only annotation lines")
	keys("u")
	equal(2, vim.api.nvim_buf_line_count(s.composer), "Native undo restores deleted annotation line")
	keys("<C-r>")
	equal(1, vim.api.nvim_buf_line_count(s.composer), "Native redo deletes it again")
	keys("q")
	equal("", vim.fn.reg_recording(), "q does not start macro recording")
	keys("QaA!<Esc>Q@a")
	equal(
		{ "Verify!!" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"Q records macros in annotations"
	)
	keys(":wq<CR>:Annotations new<CR>Old note<Esc>Sreplacement note<Esc>0sR<Esc>")
	equal(
		{ "Replacement note" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"s/S still edit inside annotations"
	)
	keys("0RNew<Esc>")
	equal(
		{ "Newlacement note" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"R replaces annotation text instead of refreshing"
	)
	keys(":wq<CR>")
	vim.fn.setreg("b", "Start ", "v")
	keys('"bP')
	equal({ "Start " }, vim.api.nvim_buf_get_lines(s.composer, 0, -1, false), "Source paste preserves named register")
	keys("Aone two note<Esc>0")
	keys("2dw")
	equal(
		{ "two note" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"Native delete preserves count inside an annotation"
	)
	keys(":wq<CR>")
	equal(5, #s.comments, "Closed annotations remain separate even at the same source line")
	equal(
		"Check the expiry boundary too.",
		s.comments[2].text,
		"A fresh annotation does not overwrite earlier feedback"
	)
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "All native annotation edits leave source untouched")
	equal(index_before, run({ "write-tree" }), "Native s/S bindings never stage source")

	review.add_comment(anchor("new", 5), "Reconcile this feedback with the latest agent edits.", s.comments[1].id)
	local mutated = vim.deepcopy(changed)
	mutated[5] = "    return 'external edit'"
	vim.fn.writefile(mutated, root .. "/auth.lua")
	vim.cmd.write()
	local stale_path = s.last_submission
	local stale_payload = feedback.read(stale_path)
	equal("changed", stale_payload.snapshot_status[s.current.id], "Stale feedback is allowed and explicitly labeled")
	equal(s.current, stale_payload.snapshots[s.current.id], "Stale submission retains the original reviewed snapshot")
	equal(s.comments, stale_payload.comments, "Stale feedback keeps exact comment coordinates and selected text")
	equal(mutated, vim.fn.readfile(root .. "/auth.lua"), "Submitting stale feedback leaves agent edits untouched")
	fails(function()
		git.stage(root, s.current, s.diff.changes[1])
	end, "Reviewed content changed")
	equal(index_before, run({ "write-tree" }), "Stale staging leaves index unchanged")
	equal(changed, vim.api.nvim_buf_get_lines(s.new_buf, 0, -1, false), "External edits do not mutate snapshot")
	vim.fn.writefile(changed, root .. "/auth.lua")
	equal(stale_path, review.submit(), "Changed freshness alone cannot create a duplicate submission")
	equal(stale_payload, feedback.read(stale_path), "Existing payload remains immutable when source changes again")
	review.add_comment(anchor("new", 5), "Another unsent note.", s.comments[1].id)
	vim.cmd("ReviewRetry")
	equal(
		stale_path,
		require("rediff.harness").get(root).last.path,
		"ReviewRetry sends the saved payload, not edited drafts"
	)
	local binary = assert(vim.uv.fs_open(root .. "/auth.lua", "w", 384))
	assert(vim.uv.fs_write(binary, "binary\0content", 0))
	assert(vim.uv.fs_close(binary))
	local unverified_payload = feedback.read(review.submit())
	equal(
		"unverified",
		unverified_payload.snapshot_status[s.current.id],
		"Unreadable current context does not discard feedback"
	)
	equal(
		s.current,
		unverified_payload.snapshots[s.current.id],
		"Unverified feedback still contains only reviewed source"
	)
	vim.fn.writefile(changed, root .. "/auth.lua")
	review.leave()
	equal(original_tab, vim.api.nvim_get_current_tabpage(), "Return to original tab")
	review.open()
	equal(5, #review.state.comments, "Draft comments survive reopening")
	review.archive()
	s = review.state
	keys("<Tab>")
	vim.api.nvim_win_set_cursor(s.new_win, { 16, 0 })
	keys("VjiPreserve the refresh contract.<Esc>")
	equal(
		{ "Preserve the refresh contract." },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"Visual entry types into the annotation"
	)
	equal("line", s.draft.anchor.selection.kind, "Visual mapping captures the native selection")
	equal(
		{ "function M.refresh(token)", "  return nil" },
		s.draft.anchor.selection.text,
		"Visual mapping scopes two exact lines"
	)
	local before_close = s.last_submission
	keys(":q<CR>")
	equal(nil, s.composer, "Native q closes the annotation")
	equal(before_close, s.last_submission, "Closing an annotation does not send feedback")
	equal(0, #s.comments, "Unwritten annotation never enters the batch")
	vim.api.nvim_win_set_cursor(s.new_win, { 16, 0 })
	keys("Vji<Esc>")
	equal(
		{ "Preserve the refresh contract." },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"Reopening the same selected range restores its draft"
	)
	keys(":q<CR>")
	keys("i<Esc>")
	equal(
		{ "" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"A different selection in the same hunk has an independent draft"
	)
	keys("iDiscard this too<Esc>:q!<CR>")
	equal(0, #s.comments, "Forced close does not save a draft into the batch")
	vim.api.nvim_win_set_cursor(s.new_win, { 16, 0 })
	keys("Vji<Esc>gg0cGSaved range note<Esc>:w<CR>")
	equal(17, s.comments[1].line_end, "Annotation write preserves exact visual range")
	equal(before_close, s.last_submission, "Annotation write is local, not a submission")
	equal(nil, s.composer, "Visual annotation write also closes its editor")
	keys("iUNSAVED NOTE<Esc>")
	vim.api.nvim_set_current_win(s.new_win)
	keys(":w<CR>")
	equal(1, #feedback.read(s.last_submission).comments, "Review write excludes unsaved annotation edits")
	equal(
		"Saved range note",
		feedback.read(s.last_submission).comments[1].text,
		"Review write sends only saved notes, not open composer text"
	)
	vim.api.nvim_set_current_win(s.composer_win)
	keys(":q<CR>")
	equal("Saved range note", s.comments[1].text, "q retains the edit separately from the saved note")
	vim.api.nvim_win_set_cursor(s.new_win, { 17, 0 })
	keys(":Annotations new<CR>Second saved annotation<Esc>:wq<CR>")
	equal(2, #s.comments, "wq saves a separate annotation without sending")
	keys(":w<CR>")
	local submitted = feedback.read(s.last_submission)
	equal(s.comments, submitted.comments, "Review write sends both saved annotations")
	equal(2, #s.comments, "Sending retains the saved batch")
	-- Delete only visible matching anchors; overlapping notes require a choice.
	local old_note = review.add_comment(anchor("old", 17), "Keep old-side note")
	vim.api.nvim_win_set_cursor(s.new_win, { 17, 0 })
	local select = vim.ui.select
	vim.ui.select = function(items, _, choose)
		equal(2, #items, "Deletion picker includes only new-side overlapping notes")
		choose(items[2])
	end
	keys("d")
	vim.ui.select = select
	equal(2, #s.comments, "d removes only the chosen overlapping annotation")
	keys("d")
	equal({ old_note }, s.comments, "d inside the range removes the note, not the opposite side")
	keys("d")
	equal(nil, s.composer, "d with no matching note does not open an editor")
	equal(submitted, feedback.read(s.last_submission), "Deletion cannot alter an already-submitted payload")
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "Annotation deletion does not change source")
	equal(index_before, run({ "write-tree" }), "Annotation deletion does not stage source")
	review.archive()
	keys("iDiscard on leaving Review<Esc>")
	review.leave()
	review.open()
	s = review.state
	equal(0, #s.comments, "Leaving Review does not save an unwritten annotation")
	keys("<Tab>")
	keys("i<Esc>")
	equal(
		{ "" },
		vim.api.nvim_buf_get_lines(s.composer, 0, -1, false),
		"Reopening Review also starts a fresh annotation"
	)
	keys(":q<CR>")
	review.archive()

	local thread = "T-00000000-1111-2222-3333-444444444444"
	local amp = { "rediff-harness", "amp", thread }
	vim.cmd("ReviewHarness amp " .. thread)
	equal(amp, feedback.command(s.harness), "Command binds Amp to an explicit thread")
	review.leave()
	review.open()
	s = review.state
	equal(amp, feedback.command(s.harness), "Harness binding persists per repository")
	fails(function()
		review.select_harness("amp", "--last")
	end, "session ID")
	equal(amp, feedback.command(s.harness), "Invalid binding leaves previous target intact")
	fails(function()
		feedback.command(nil, { harness = "amp" })
	end, "Select a session")
	equal(
		{ "rediff-harness", "claude", "other-session" },
		feedback.command({ name = "claude", session = "other-session" }),
		"Claude uses its own adapter"
	)
	equal(
		{ "/custom/receiver", "arg with spaces" },
		feedback.command({ name = "custom" }, { feedback_command = { "/custom/receiver", "arg with spaces" } }),
		"Custom argv retains argument boundaries"
	)
	local amp_id = feedback.enqueue(root, { { text = "same feedback", side = "old" } }, {}, amp)
	equal(
		amp_id,
		feedback.enqueue(root, { { side = "old", text = "same feedback" } }, {}, amp),
		"Canonical IDs ignore object key insertion order"
	)
	equal(
		false,
		amp_id
			== feedback.enqueue(
				root,
				{ { text = "same feedback", side = "old" } },
				{},
				{ "rediff-harness", "amp", "another-thread" }
			),
		"Changing target cannot reuse an earlier receipt"
	)
	review.select_harness("none")
	equal({}, feedback.command(s.harness), "Local outbox can be selected without an agent")
	dofile(tests .. "/harness.lua")(root, equal, fails, keys)
	dofile(tests .. "/review-lifecycle.lua")(root, equal, fails, keys)
	s = review.state

	-- A partially staged file must show distinct HEAD/index/worktree states.
	vim.api.nvim_set_current_win(s.new_win)
	vim.api.nvim_win_set_cursor(s.new_win, { 5, 0 })
	keys("s")
	local staged = git.snapshot(root, { path = "auth.lua", group = "staged" })
	local expected_index = vim.deepcopy(baseline)
	expected_index[5] = changed[5]
	equal(expected_index, git.lines(staged.new), "Only first hunk staged")
	equal(baseline, git.lines(staged.old), "Staged old side is HEAD")
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "Staging leaves worktree unchanged")
	review.refresh()
	equal(true, vim.list_contains(sidebar(), " ▾ STAGED (1)"), "Staging updates visible count")
	equal("unstaged", s.current.group, "Hunk staging keeps the remaining unstaged comparison selected")
	local notify, notice = vim.notify, nil
	vim.notify = function(message)
		notice = message
	end
	vim.cmd("ReviewUnstage hunk")
	vim.notify = notify
	equal(true, notice:find("Select a STAGED entry", 1, true) ~= nil, "Explicit unstage rejects unstaged hunks")
	equal(
		expected_index,
		git.lines(git.snapshot(root, { path = "auth.lua", group = "staged" }).new),
		"Rejected unstage leaves index intact"
	)
	review.show(1)
	equal("staged", s.current.group, "Staged entries appear first")
	equal(expected_index, vim.api.nvim_buf_get_lines(s.new_buf, 0, -1, false), "Staged pane shows index not worktree")
	vim.api.nvim_set_current_win(s.tree_win)
	keys("]")
	equal("staged", s.current.group, "A single staged hunk wraps without entering unstaged")
	-- Scripts use the uppercase command; real typed aliases are covered by test_ui.py.
	vim.cmd("Focus unstaged")
	equal("unstaged", s.current.group, "Focus unstaged explicitly selects unstaged")
	equal(s.tree_win, vim.api.nvim_get_current_win(), "Group command retains sidebar focus")
	equal("auth.lua", s.current.path, "Partially staged file is independently reviewable")
	equal(17, vim.api.nvim_win_get_cursor(s.new_win)[1], "Unstaged view targets the remaining hunk")
	keys("[")
	equal(false, s.current.group == "staged", "Previous hunk cannot leave unstaged")
	vim.cmd("Focus staged")
	equal("staged", s.current.group, "Focus staged explicitly returns to staged")
	equal(5, vim.api.nvim_win_get_cursor(s.new_win)[1], "Staged hunk has its own coordinates")
	vim.api.nvim_set_current_win(s.new_win)
	fails(function()
		review.stage(false, false)
	end, "Select an UNSTAGED")
	vim.notify = function(message)
		notice = message
	end
	vim.cmd("ReviewStage hunk")
	vim.notify = notify
	equal(true, notice:find("Select an UNSTAGED", 1, true) ~= nil, "Explicit stage rejects staged hunks")
	equal(
		expected_index,
		git.lines(git.snapshot(root, { path = "auth.lua", group = "staged" }).new),
		"Rejected stage leaves index intact"
	)
	equal(nil, s.composer, "s/S never open an annotation in source panes")
	vim.api.nvim_set_current_win(s.old_win)
	keys("S")
	equal(index_before, run({ "write-tree" }), "S from old source pane unstages the file")
	vim.api.nvim_set_current_win(s.new_win)
	vim.cmd("Focus unstaged")
	vim.cmd("ReviewStage hunk")
	review.show(1)
	vim.cmd("ReviewUnstage hunk")
	equal(index_before, run({ "write-tree" }), "Unstage restores index")
	local function select_tree(path, group)
		assert(
			vim.wait(5000, function()
				return s.order_job == nil
			end),
			"Review ordering timed out"
		)
		vim.api.nvim_set_current_win(s.tree_win)
		for row, index in pairs(s.rows) do
			local entry = s.entries[index]
			if entry.path == path and entry.group == group then
				vim.api.nvim_win_set_cursor(s.tree_win, { row, 0 })
				return
			end
		end
		error("Missing tree entry " .. path .. " " .. group)
	end
	select_tree("plan.md", "untracked")
	fails(function()
		review.stage(false)
	end, "Focus a source pane")
	keys("S")
	equal(
		{ "plan.md" },
		vim.split(vim.trim(run({ "diff", "--cached", "--name-only" })), "\n"),
		"Sidebar stages selected file, not displayed diff"
	)
	equal(s.tree_win, vim.api.nvim_get_current_win(), "File staging preserves sidebar focus")
	equal(
		"removed.lua",
		s.entries[s.rows[vim.api.nvim_win_get_cursor(s.tree_win)[1]]].path,
		"Staging last file selects previous unstaged file"
	)
	select_tree("plan.md", "staged")
	vim.cmd("ReviewUnstage file")
	equal(index_before, run({ "write-tree" }), "Sidebar command unstages whole new file")
	select_tree("auth.lua", "unstaged")
	vim.cmd("ReviewStage file")
	equal(
		changed,
		git.lines(git.snapshot(root, { path = "auth.lua", group = "staged" }).new),
		"File command stages both hunks"
	)
	equal(
		"removed.lua",
		s.entries[s.rows[vim.api.nvim_win_get_cursor(s.tree_win)[1]]].path,
		"Staging first file selects next unstaged file"
	)
	select_tree("auth.lua", "staged")
	keys("S")
	equal(index_before, run({ "write-tree" }), "Sidebar shortcut toggles staged file back to unstaged")
	equal(changed, vim.fn.readfile(root .. "/auth.lua"), "Stage and unstage preserve source text")
	local deleted = git.snapshot(root, { path = "removed.lua", group = "unstaged" })
	equal("local obsolete = true\nreturn obsolete\n", deleted.old, "Deleted lines remain reviewable")
	equal("", deleted.new, "Deleted new side is empty")
	review.refresh({ path = "removed.lua", group = "unstaged" })
	vim.api.nvim_set_current_win(s.old_win)
	fails(function()
		review.stage(false)
	end, "Deleted files")
	git.stage(root, deleted)
	git.stage(root, git.snapshot(root, { path = "removed.lua", group = "staged" }))
	equal(index_before, run({ "write-tree" }), "Whole-file deletion can be unstaged")

	-- Different side coordinates must not be treated as identical line numbers.
	local shifted = vim.deepcopy(changed)
	table.insert(shifted, 2, "-- New header")
	vim.fn.writefile(shifted, root .. "/auth.lua")
	review.refresh()
	review.show(1)
	vim.api.nvim_set_current_win(s.old_win)
	keys("]")
	equal(5, vim.api.nvim_win_get_cursor(s.old_win)[1], "Old-side hunk keeps original line after insertion")
	equal(6, vim.api.nvim_win_get_cursor(s.new_win)[1], "New-side hunk accounts for inserted line")
	keys("]")
	equal(17, vim.api.nvim_win_get_cursor(s.old_win)[1], "Later original hunk is not shifted")
	equal(18, vim.api.nvim_win_get_cursor(s.new_win)[1], "Later modified hunk is shifted")
	keys("[")
	equal(6, vim.api.nvim_win_get_cursor(s.new_win)[1], "Reverse navigation synchronizes both sides")

	vim.fn.writefile({}, root .. "/zzz-empty.txt")
	review.refresh({ path = "removed.lua", group = "unstaged" })
	select_tree("removed.lua", "unstaged")
	vim.api.nvim_set_current_win(s.old_win)
	vim.api.nvim_win_set_cursor(s.old_win, { 2, 0 })
	keys("]")
	equal("plan.md", s.current.path, "Forward navigation skips hunkless files")
	keys("[")
	equal("removed.lua", s.current.path, "Backward navigation skips hunkless files")
	keys("]]")
	equal("auth.lua", s.current.path, "Forward wrap skips hunkless files")
	equal(1, s.selected_hunk, "Forward wrap selects the first hunk")
	keys("[")
	equal("plan.md", s.current.path, "Backward wrap also skips hunkless files")
	vim.fn.writefile({ "Agent changed this plan" }, root .. "/plan.md")
	review.refresh()
	equal("Agent changed this plan\n", s.current.new, "Refresh displays the agent's changed file")
	-- Leave only a hunkless file in UNSTAGED in this disposable fixture.
	for _, entry in ipairs(git.entries(root)) do
		if entry.group ~= "staged" and entry.path ~= "zzz-empty.txt" then
			git.stage(root, git.snapshot(root, entry))
		end
	end
	review.refresh()
	review.show(#s.entries)
	vim.api.nvim_set_current_win(s.tree_win)
	keys("][")
	equal("zzz-empty.txt", s.current.path, "A group without hunks keeps its selected file")
	equal(s.tree_win, vim.api.nvim_get_current_win(), "A group without hunks retains sidebar focus")

	review.leave()
	equal(0, vim.fn.maparg("]", "n", false, true).buffer or 0, "Review bracket mapping does not leak into editing")
	-- Exact selections: reversed, multibyte, blockwise tabs and exclusive endpoints.
	vim.cmd.enew()
	local buf = vim.api.nvim_get_current_buf()
	vim.bo[buf].tabstop = 4
	vim.api.nvim_buf_set_lines(buf, 0, -1, false, { "aéXYZ", "123456", "\tABC", "abcdef" })
	vim.o.selection = "inclusive"
	local region = selection.capture(buf, "v", { buf, 1, 4, 0 }, { buf, 1, 2, 0 })
	equal({ "éX" }, region.text, "Reversed Unicode selection uses byte positions")
	region = selection.capture(buf, "V", { buf, 2, 1, 0 }, { buf, 1, 1, 0 })
	equal({ "aéXYZ", "123456" }, region.text, "Reversed line selection")
	vim.o.virtualedit = "block"
	vim.cmd.normal({ args = { vim.api.nvim_replace_termcodes("<C-v>", true, false, true) }, bang = true })
	region = selection.capture(buf, "\22", { buf, 4, 4, 0 }, { buf, 3, 1, 1 })
	equal("block", region.kind, "Block kind retained")
	equal({ "   ", "bcd" }, region.text, "Partial-tab block retains exact visible text")
	equal(1, region.spans[1].start_offset, "Partial-tab start offset retained")
	equal(4, region.spans[1].end_offset, "Partial-tab end offset retained")
	vim.cmd.normal({ args = { vim.api.nvim_replace_termcodes("<Esc>", true, false, true) }, bang = true })
	vim.o.selection = "exclusive"
	region = selection.capture(buf, "v", { buf, 2, 2, 0 }, { buf, 2, 5, 0 })
	equal({ "234" }, region.text, "Exclusive endpoint is excluded")

	-- Real receiver process: ACK, failed delivery, wrong ACK and explicit retry.
	local id, submission = feedback.enqueue(root, { { text = "transport test" } }, {})
	local function deliver(mode, retry)
		local status
		feedback.deliver(
			root,
			id,
			submission,
			{ vim.v.progpath, "--headless", "-u", "NONE", "-l", tests .. "/receiver.lua", mode },
			retry,
			function(value)
				status = value
			end
		)
		assert(
			vim.wait(10000, function()
				return status ~= nil
			end),
			"Receiver timed out"
		)
		return status
	end
	equal("failed", deliver("fail").status, "Nonzero receiver exit retains failed state")
	equal(true, vim.fn.filereadable(submission) == 1, "Failed delivery preserves payload")
	equal("failed", deliver("ok").status, "Repeated write reports the failure without throwing or resending")
	equal({ "1" }, vim.fn.readfile(submission .. ".calls"), "Failed batch is not automatically resent")
	feedback.write(feedback.directory(root) .. "/" .. id .. ".status.json", { status = "running" })
	equal("uncertain", deliver("ok").status, "An interrupted delivery remains uncertain until explicit retry")
	equal({ "1" }, vim.fn.readfile(submission .. ".calls"), "Uncertain batch is not automatically resent")
	equal("failed", deliver("wrong-id", true).status, "Mismatched acknowledgment rejected")
	equal("completed", deliver("ok", true).status, "Explicit retry receives acknowledgment")
	equal("completed", deliver("ok").status, "Completed batch is not resent")
	equal({ "3" }, vim.fn.readfile(submission .. ".calls"), "Exactly three receiver executions")
	equal(id, feedback.enqueue(root, { { text = "transport test" } }, {}), "Dedupe persists across reads")
	dofile(tests .. "/revert.lua")(equal, fails)
	dofile(tests .. "/awareness.lua")(equal)
	dofile(tests .. "/input.lua")(equal)
	dofile(tests .. "/priority.lua")(equal)
	print(string.format("PASS: %d assertions", assertions))
end

local ok, err = xpcall(test, debug.traceback)
if review.state then
	pcall(review.leave)
end
vim.fn.delete(root, "rf")
if not ok then
	io.stderr:write(err .. "\n")
	vim.cmd("cquit 1")
end
vim.cmd("qa!")
