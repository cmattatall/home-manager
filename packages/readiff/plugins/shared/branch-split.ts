export const stackedPrSkillRequest = 'Load the stacked-prs skill before handling this request. Keep the requested scope and approval boundaries.'

const branchSplitGuidance = `Optimize for human reviewability. There is no line-count cap.

${stackedPrSkillRequest}

Use any explicitly named scope. Otherwise identify this thread's work, including relevant uncommitted changes and commits relative to the appropriate base. Inspect repository guidance, Git state, and publication status. Do not assume all changes in a shared checkout belong to this task. Ask if ownership or the base is ambiguous.

Shape the stack around actual dependencies. Orthogonal changes may form independent branches based on the target branch or a shared prerequisite. Use a linear chain when each PR depends on the preceding PR. Each PR must be valid with its ancestors, without requiring descendants or sibling branches. Review its incremental diff against its parent.

Give every branch in the stack, including all branches based directly on the target, a common task-specific prefix so the branches are easy to search and filter. For example: auth-refresh/foundation, auth-refresh/api, and auth-refresh/ui. Keep the target branch's existing name, such as main.

Each PR should have one coherent purpose. Order by actual dependencies. Put necessary, behavior-preserving preparatory refactors before the changes they enable and keep them separate from behavior changes. Do not add unrelated cleanup or force a split that makes the work harder to understand. One PR is acceptable when further splitting would be artificial.

Plan splits at the hunk level and identify intermediate versions when needed. File boundaries and existing commits are not mandatory PR boundaries. Keep tests, fixtures, documentation, and configuration with the behavior or contract they establish. Do not defer required tests to a final testing PR.

Early PRs may contain unused preparatory code when a later PR in this stack needs it, it can be meaningfully reviewed and tested now, and it has no unintended runtime effects or premature public exposure. Do not weaken checks, add dummy callers, or introduce speculative abstractions to make a boundary pass.

Show a table in dependency order with branch names, parent bases, proposed PR titles, and incremental diff sizes as +added / -deleted lines for every branch. Measure each slice against its own parent, including in-scope uncommitted and untracked content. Use Git diff statistics where measurable, label estimates explicitly, and report binary changes separately from line counts. Show the sum of incremental additions and deletions, counting each branch once. These counts describe review size.`

export const branchSplitProposeRequest = `Propose how to split the current work into reviewable branches and PRs. This is a read-only planning request. Leave files, staging, branches, worktrees, and remote state unchanged. Do not create commits, register branches, push, or open PRs.

${branchSplitGuidance}

Explain the proposed boundaries and validation needed for each branch. Report assumptions, ownership ambiguities, and blockers. Distinguish planned checks from checks already run. Finish with the proposal only and wait for an execution request.`

export const branchSplitPushRequest = `Split the current work into reviewable branches and publish the resulting PRs after explicit publication approval. Reuse a proposal already agreed in this thread, adjusting it only when the current work or validation requires it.

${branchSplitGuidance}

Split interleaved hunks and reconstruct intermediate versions as needed to implement the boundaries.

Preserve the intended final behavior and public contracts of the original work. Before restructuring, capture a recoverable snapshot of both content and staging, including staged, unstaged, and untracked changes. Preserve unrelated changes and their staging and keep existing published refs untouched. This command authorizes creating local branches and commits and restructuring only in-scope unpublished work. Pushing, creating or updating remote PRs, rewriting published history, deploying, or discarding work require separate explicit approval. If safe restructuring is blocked, return the proposed stack and the specific blocker.

At every proposed PR tip, run the applicable build/type checks, formatting checks, lint, and tests using only that PR and its ancestors. Repair invalid boundaries by moving related changes together or merging PRs. Keep checks enabled. Report pre-existing failures and unavailable checks accurately. Compare the final combined change across all tips with the captured original, explain any differences, and verify preserved behavior.

Finish stack preparation in the user's active checkout. Temporary worktrees may be used for reconstruction and validation. The final handoff must leave the active checkout on a stack tip with no duplicate in-scope changes. For a linear stack, use its top branch. For a branched stack, select one tip and report which in-scope work is on the other tips. Before switching, verify that every in-scope staged, unstaged, and untracked change is represented across the final stack branches. If preserving unrelated changes and their staging prevents switching safely, report the specific blocker.

Separate local preparation from publication. Local completion requires registered gh stack branches for GitHub repositories, validated incremental boundaries, and a reconciled active checkout. If publication approval is missing, finish local preparation and ask for approval to publish to the specific remote. Open PRs as ready for review unless the user explicitly requests draft PRs. Select submission options explicitly. After publication, verify PR descriptions and draft status. Correct any newly opened PR whose draft status differs from the requested state.

Report measured diff sizes for the completed branches in the table, validation results at each boundary, any blockers, and published PR links when available. Include the active branch, remaining staged, unstaged, and untracked changes and their ownership, and whether the stack is local or published.`
