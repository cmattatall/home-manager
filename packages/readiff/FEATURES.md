# Feature list

rediff is a portable, Nix-packaged Neovim configuration with ordinary
editing and a protected, side-by-side Git Review workspace. Review supports
exact-range comments, local drafts/outbox, explicit staging, and Amp, Claude,
or custom feedback receivers. It intentionally does not claim complete
revdiff parity.

## Navigation and review progress

- Interactive launches inside Git without file arguments open Review automatically;
  **Space q** returns to editing. File arguments open directly for editing.
  Outside Git, startup stays in ordinary editing without a sidebar.
  Review starts focused on the file tree, with the first diff previewed;
  **Tab** moves into the diff for hunk navigation and staging.
  Headless runs open neither. Startup does not send feedback or change the index.
- **:view split** / **:view merged** selects side-by-side or unified presentation;
  **:view** toggles. Merged deletions are display-only; use split to select old text.
  Review reopens each worktree with the layout chosen there.
  Difftastic supplies syntax-aware token highlights, with green additions and red
  deletions. Native text alignment and Git staging stay independent; tool failures
  or oversized files retain ordinary text highlights.
- The sidebar has **STAGED** and **UNSTAGED** sections. Untracked files appear in
  UNSTAGED with `U`; `M`, `R`, `A`, and `D` identify modified, Git-detected renamed,
  added, and deleted paths. **h/Left** collapses a section (**▸**); **l/Right** or
  **Enter** expands it (**▾**) and restores its selected file. Enter never collapses.
  **j/k** and **Up/Down** skip
  hidden files and stop on collapsed or empty headers, highlighting the selection.
  Staging/unstaging advances to the next
  entry in the same group, or the previous one at the end. An exhausted group
  keeps header focus through refresh; further **S** presses change nothing.
  Tree navigation skips nonempty expanded headers and blank rows.
  Moving onto a file row immediately displays its diff while retaining tree focus.
  The full-row highlight follows that file; normal cursor styling returns on exit.
- **Space e** / `:ft` / `:Explorer` focuses the Git sidebar in Review and Neo-tree
  while editing. **Space d** / `:FocusDiff` focuses the diff or editor.
  **Space E** toggles ordinary Neo-tree while editing and is focus-only in
  Review. **Tab** switches tree/diff focus in Review.
- **Ctrl-A / Ctrl-E** move to the start/end of the line in Insert mode and
  command/search input, including annotations.
  Normal-mode Vim bindings remain unchanged.
- **Option+Left/Up/h/k** moves backward by a word; **Option+Right/Down/l/j**
  moves forward. Works in Normal, Visual, Insert, and command/search input.
  Terminals must send Option as Alt/Meta; Esc-b/Esc-f word-key sequences work too.
- **s** in a Review source pane toggles staging for the current hunk; **S** toggles
  staging for the entire file from either the sidebar or a source pane.
  Staging a hunk advances to the next remaining UNSTAGED hunk, wrapping across
  files. When none remain, focus rests on the UNSTAGED header, not STAGED.
  Inside annotations and ordinary files, native `s`/`S` editing is unchanged.
- **]** / **[** cycle through hunks across visible files within the current
  STAGED or UNSTAGED group, including untracked files, and accept counts.
  **:fs** / **:focus staged** selects the first visible staged file;
  **:fu** / **:focus unstaged** selects the first visible unstaged file.
  Both preserve pane focus; an empty group leaves the selection unchanged.
  **Space j/k** select the next/previous changed file across groups.
- **Space f** / `:Files` fuzzy-finds nonignored project files while editing;
  in Review it finds all changed entries, keeping staged and unstaged
  instances distinct. **Space /** / `:Search` searches saved project contents
  while editing and old plus new lines (including deletions) in Review.
  **Enter** chooses and **Esc** cancels. Native `/`, `n`, and `N` remain
  current-buffer search.
- **Option+Enter** / **gd** peeks at symbol definitions asynchronously in editing
  and Review, without opening an editing tab. Nix bundles servers for Lua, Nix, Python, JS/TypeScript,
  Go (`gopls`), and Rust (`rust-analyzer`). Go/Rust use your project's toolchains.
  The terminal must forward Alt/Meta+Enter.
- **Space l** peeks at symbols, functions, structs, and types in editing and Review;
  press it again to expand the read-only source browser. Automatic display uses the same
  combined lookup and is toggled through `DefinitionPreviewAutoToggle` in the
  command palette. **K** and **gT** are disabled; **gk** retains native movement.
  **:lsp help** opens the shared inspection shortcuts and automatic-display status.
  References, implementations, and symbol lists preserve Review's red/green panes;
  source-changing LSP shortcuts are disabled in Review.
- **Space p** / `:Commands` fuzzy-searches native and plugin commands in Editing
  and Review. `?` opens help; `:help rediff-commands` lists editor commands
  with their arguments and meanings.
- Connected Amp file-edit events trigger Review refreshes. Three-second polling
  catches other edits/index changes. Normal-mode tree/diff focus
  allows refresh; annotation editing, typing, selections, commands, pickers, and
  delivery defer it. Selection and focus stay put. **Space R** refreshes immediately.
  Typing in an embedded harness terminal does not pause refresh.
  Home Manager's `programs.rediff.reviewRefreshInterval` (JSON:
  `review_refresh_interval`) sets whole seconds; `0` disables polling, not events.
  Leave and re-enter Review after changing settings.
- Changes since the last accepted local-harness send get violet **◆** file/hunk
  indicators, with a brief tree pulse. After a changed hunk is visible for one
  second in a focused diff pane, its indicator becomes cyan **◇** (seen, not
  approved). Tree previews do not mark hunks seen. The initial Review contents
  are the baseline before the first send; awareness is session-local and automatic.
  `:help rediff-git` explains the colors and baseline rules.
- The bottom Review bar shows the current branch, or `@short-SHA` for detached
  HEAD. It updates with manual/live refresh and worktree switching.
- **:worktree list** / **:worktree switch** opens a worktree chooser;
  **:worktree switch branch-or-path** switches directly. **:worktree new** asks
  for a new branch, creates a sibling checkout, and starts the selected harness
  in a terminal tab there. **:harness use amp** / **:harness use claude** persists
  the launch type per worktree. New worktrees inherit that type, not a feedback
  connection or drafts. Existing dirty buffers and saved annotations stay with
  their original checkout. The CLI must already be installed/authenticated.

## Revdiff parity inventory

Implemented: tree/diff focus and pane switching; cross-file counted hunk and
file navigation; fuzzy file/content search; staged/unstaged groups and status badges;
hunk/file staging; protected diffs;
line/range feedback drafts; help; live/manual refresh; and worktree switching
and creation with a selected harness process. `:git` provides commit comparisons,
line, full-file and inline blame, and clickable GitHub PR links in editing and Review.
PR links are displayed, never opened on the remote SSH host.

Partial: annotations support native editing, exact ranges, fuzzy discovery and
next/previous navigation, but not revdiff's file/hunk scopes. Display and
command-palette parity is selective.

Pending: Review hover/reference navigation; collapsed
and compact diff presentation; file/hunk-level annotations; and
the remaining view toggles, filters, and general commands in the revdiff fork.

## Live harness steering

Built-in harnesses receive JSON with overarching `rules` once, then context and
`annotations`. There is no prose prefix or trailing epilogue.
Rules require permission for Git/PR actions unless explicitly authorized in
the feedback. Annotations retain absolute paths, old/new side, Git group, and
snapshot status.
Visual **a** annotates the whole character, line, or block selection; column
ranges and partial-tab offsets accompany character/block references.
Stale/unverified, old-side, and character/block annotations include a selected
source excerpt capped at five lines and 400 characters, with truncation marked.
Current new-side line annotations remain reference-only. Full files, patches,
and complete selections stay in the local outbox. Archive paths are local to
rediff; remote agents may need historical context supplied separately.
Custom receivers still receive the complete JSON payload.

Annotation `:w` adds the note
to the review and closes the panel. `:w` from a diff pane or Git
sidebar sends the saved batch. An empty batch shows a notice. Success updates
the status bar quietly, without a receipt-path notification or Enter prompt.
Accepted/completed delivery deletes sent notes, preserving newer notes and edits.
`:ReviewSave` keeps notes, unfinished drafts, and their original source snapshots
across editor restarts without sending. Sending also saves the review first.
Unsaved reviews participate in native Vim quit checks. `:confirm qa` offers to
save or discard changes, and `:qa!` discards changes since the last save.
See `:help rediff-drafts` for the full save, send, and quit behavior.
Submitted payloads and receipts remain in the outbox for inspection/retry.

Closing an annotation with `Esc`, `:q`, or `:q!` keeps its draft for the same
line/range in this editor session. `:wq` adds the note to the review and closes.
Unwritten edits remain separate from the saved feedback batch.
Notes appear below their source range as a small orange icon and orange text,
without a label or border.
**@** / `:annotations list` / `:al` opens a fuzzy
picker over filenames and note text; Enter jumps to the note. **i** on an
annotated source line edits that note (choose if several overlap), preserving
its ID and anchor. **} / {** or `:annotations next` / `prev` cycle through saved
notes from the tree or diff panes, accepting counts such as **3}**. Ordinary
files and annotation text retain native paragraph motions.
`:annotations new` creates a separate note on the same line. Jumps display
the original snapshot; **Space R** returns to current files and live refresh.
Saved notes remain in the batch. **d** in a source pane deletes a
note covering the cursor, with a picker if several overlap; it never deletes
source or retracts sent feedback.

`:Harness install amp` installs the readiff bridge and the independent desloppify
plugin after confirmation, leaving other plugin files untouched. Desloppify adds
coding guidance on every turn and a `code: desloppify` cleanup command in Amp.
With a selected live Amp target, it then asks that thread to call
`reload_plugins`; queued acknowledgment is not proof the reload completed.
Without a live target, reload manually once and use `:harness connect amp`.
It preserves Home Manager symlinks, does not install the Amp CLI, and never
sends annotations as part of installation.

`:Harness use amp` selects Amp and discovers sessions for this checkout: one
match connects directly, multiple matches open the harness panel. No matches or
cancelling preserves any compatible binding. `:Harness connect amp` and
`:Harness list` open the searchable connection/activity panel across worktrees.
Use `/` to filter, Enter to connect/disconnect, `r` to give a local alias, `d` to disconnect,
and `c` to show only connected harnesses. Amp streams state and active tool names;
running agents show a spinner. Other providers show unknown activity.

Annotations stay bound to a harness in their own worktree.
`:Harness open` / `:ho` opens an embedded terminal for
typing to an agent directly.
Claude has no live discovery adapter; use `:ReviewHarness claude SESSION_ID`.
Connecting never launches an agent or sends feedback. `:Harness status` and
`:Harness retry` refer to the worktree binding and its last annotation submission.
Disconnecting keeps saved annotations and does not stop the agent. An ACK is not
a completed agent turn.

Typed `:harness` and `:ho` expand to `:Harness` and `:Harness open`; scripts
must use uppercase Neovim custom-command names. This live transport is separate
from `:ReviewHarness amp THREAD`, which starts an Amp CLI continuation. This
repository owns the readiff plugin, installer, and tests under `plugins/amp/`.
Home Manager can install it; Home Manager and shell installs require a manual
reload. The registry is
`~/.cache/rediff/amp` with no legacy discovery. Feedback uses rules-first JSON
without a prose prefix or epilogue. Startup revalidates a saved live Amp binding
by thread ID and worktree, replacing expired endpoint paths without sending.
If that session is gone, one live match in the current worktree connects
automatically; otherwise run `:harness connect amp` to choose one. Other
discovery is manual, and credentials never belong in Nix or Git.
