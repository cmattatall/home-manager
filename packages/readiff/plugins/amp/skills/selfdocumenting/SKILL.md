---
name: selfdocumenting
description: "Makes code self-documenting and cuts prose. Replaces comments with better names, types, and structure, shortens comments and docstrings, removes information that belongs to other code, and rewrites READMEs for people who use the thing. Use for /selfdocumenting and for requests to reduce comment verbosity, make comments terse or human, stop leaking information or implementation details, or clean up docstrings and READMEs."
---

# Self-documenting code

The code is done when a reader who knows the language and the domain understands it from its names, types, and structure. Any prose that remains is short, describes only the code beside it, and gives a reason the code cannot show.

## Scope

Use the files, directories, commits, or PR the user named. Otherwise use this thread's changes: uncommitted edits plus the branch diff against its base. Leave comments and docs outside those changes alone.

Keep behavior the same. Rename a symbol where the current name misleads or needs a comment, and update every use. This includes exported symbols whose callers are all in this repository. Names used outside this repository, such as wire fields, JSON keys, database columns, CLI flags, published APIs, and parameters callers can pass by keyword, need the user's approval unless this same unmerged change introduced them. Treat a name as used outside when you cannot tell, including in code that was moved or extracted. List those as proposed renames.

## Review every comment and docstring in scope

Take the first step that applies:

1. **Delete it** when the name, type, or body already says it, when anyone who knows the domain would know it, or when it narrates history, plans, removed behavior, or what the code does not do. Keep a limit callers must respect, such as "not safe for concurrent use". Delete a comment that will soon go stale instead of updating it. When a configured linter requires a doc comment, write the shortest one that passes.
2. **Rename or restructure** when it explains what a field, parameter, function, or expression means. Needing that comment shows the name is wrong. Put the meaning, unit, or condition in the name, such as `temperature_deg_c`, split a dense expression into named values, or enforce it with a type or test. State booleans positively, such as `is_owned` in place of `!is_unowned`.
3. **Remove what is not local.** Ask whether an edit to some other file could make the sentence false. If so, cut it. This covers callers, call order, other modules' behavior, file paths, storage tables, ID formats, services, CI, tickets, and PRs. It also covers wording that ties general code to the one vendor, device, or tool that uses it today. When the fact matters and its owner does not document it, move it there, or report it if the owner is outside this repository.
4. **Shorten what is left** to the reason, and check it against the code. Name the concrete failure or constraint. Aim for one line in plain ASCII. The limit is two lines or a third of the code it describes, whichever is longer. Package overviews, and a type whose existence would look over-engineered without its reason, may run a few lines longer.

Then look for the opposite gap. Add a one-line reason where a reviewer would ask "why is this here?", such as a hardware quirk, a required order, a deliberate skip, the source of a measured constant, or a test whose scenario is not obvious from its name. When neither the code nor its history gives the reason, report the question instead of guessing an answer.

A comment on a workaround names the affected version and the condition or date for removing it.

Leave TODO and FIXME markers, license headers, lint suppressions, deprecation notices, and requirement or safety tags in place.

## Choose names and signatures that last

A name or signature states the role the code plays in the domain. It should stay correct when the implementation, vendor, hardware, storage, or only current caller changes. `groupMembers` survives a schema change that `groupMembershipJoinRows` does not.

Before renaming, find where the code is heading. Read the user's messages in this thread, nearby TODOs, design docs, open issues, sibling implementations, and recent commits. Then test each name and signature against the likely next step, such as a second vendor, another device type, or a new caller:

- Name the capability: `storeAttachment` in place of `uploadToS3Bucket`.
- Pass and return domain types: `Recipient` in place of a Slack channel ID. Keep vendor types inside the code that talks to the vendor.
- Use the terms of the intended design when it has already chosen them.
- Keep a specific name when the specific thing is the point, such as `parseRfc3339` or the `S3AttachmentStore` behind a general interface.

The name must also be true today. A function that handles one device type should not claim to handle all of them. Leave out parameters, options, and abstractions for cases that do not exist yet. Keep plans out of names and comments, so avoid words such as `new`, `legacy`, `v2`, and `temporary`.

When the direction is unclear and the choice would be costly to reverse, such as a name used outside this repository, keep the current name and ask the user which direction they intend.

Replace a term the project does not already use, because its readers will ask what it means.

## Examples

The name already says it, so delete the comment:

```go
// PlanOption configures planning.
type PlanOption func(*planOptions)
```

The comment carries the meaning, so move the meaning into the name:

```go
// The latest status while this install was the active update.
Status string
```

```go
LastActiveStatus string
```

The docstring describes other code, so keep only this function's contract:

```python
def attach_recipe(target, recipe):
    """Called by sign_image and sign_elf. The manifest step reads the recipe
    later through get_recipe(). Paths are omitted because build.py sets them."""
```

```python
def attach_recipe(target, recipe):
    """Attach a signing recipe to a build target."""
```

The condition needs decoding, so name its parts:

```go
if _, ok := skipped[key]; ok && a.Type == Bootloader && a.Running.SameCommit(a.Target) {
```

```go
_, appWasSkipped := skipped[key]
isBootloader := a.Type == Bootloader
alreadyCurrent := a.Running.SameCommit(a.Target)

if appWasSkipped && isBootloader && alreadyCurrent {
```

The reason is worth keeping, so keep only the reason:

```python
# This function retries the read up to three times. It is used during boot, when
# the sensor may not be ready. The first read after power-on returns stale data,
# so the result of the first attempt is thrown away before the loop starts.
```

```python
# The first read after power-on returns stale data.
```

## READMEs

First decide whether this change needs the README edit at all. Revert README edits in scope that no user of the documented thing would act on.

For each remaining paragraph, name what the reader does with it: install, configure, run, call, or choose. Delete the paragraph when there is no answer. Keep the endpoints, commands, and settings people use, and add the missing command when the README describes a tool without showing how to run it.

- State the environment once as a prerequisite, such as "Run these in the dev shell", and leave wrappers out of each snippet.
- Move a long command sequence or hand-edited config into a script when one exists or the user agrees to add one, and show the one-line call.
- Use placeholders such as `HOSTNAME` in place of real people's machines and accounts.

Compare line counts before and after. A cleanup that made the README longer needs a reason you can name, such as missing usage.

## Wording

Write each remaining sentence the way an engineer would say it to a teammate, in plain words such as "source" for "provenance". Apply the same standard to log messages, help text, and script output in scope, and update tests that match the old text.

## Before you finish

Reread the final diff once more as its reviewer. For each comment that remains, name what a reader would lose without it, and delete it when the answer is nothing. The usual failure of this task is stopping after one pass with comments that are shorter and still unnecessary.

Run the formatter, linters, and tests that cover the renamed code. Report the renames, the direction you assumed for them and where you found it, the proposed renames that need approval, and any fact you removed that has no other home. Commit or push only when the user asks.
