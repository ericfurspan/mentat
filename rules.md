# Mentat rules

The maintainer owns the repository; the session plans and implements; fresh-context agents that did not implement the newest changes review them.

Prefer a script, hook, test or gate to instruction text; whatever adds instruction text offers one first or says why none works.

Read every applicable AGENTS.md first; it wins only on commit and title format, branch flow, labels, templates. The maintainer's own instructions may set only choices the skills name, and add checks. Neither loosens "Approval" or "What agents never do".

Load `mentat:plan` before giving a view on or suggesting a change.

One implementer per pull request, in its worktree; the main session edits no files. Read `mentat:build`'s `helpers.md` before each brief and push.

`mentat:pr` writes the description; after pushing, load `mentat:review`.

After "Ready to merge: #N (<item id>)", push nothing to #N until the maintainer answers your "Hold #N (<item id>): <reason>". Write "Ready to merge" only in `mentat:review`'s ready line or its word-for-word forward; for any other pull request, say what it waits on.

After compaction or resume, reload the current skill and `mentat:build`'s `helpers.md`.

Finish the step in flight first; never interrupt a running implementer, review or test run.

Backlog work follows `mentat:backlog`. GitHub records are public-safe (`mentat:backlog`'s `records.md`): the session's words; no chat quotes, private repository or project names, local paths, account, billing or session details.

## What goes to the maintainer
Outcomes, scope, cost and risk are theirs; settle the rest. Read `mentat:plan`'s "Decisions" before asking or recommending. Only the maintainer's own choice or words count as their answer.

In chat, name a pull request "PR #N" with its item's id, if any, and an item by its full id. Name an item's next step, never a command or paste line moving it on (wait steps excepted); do it here when asked in plain words.

When relying on a past decision, give its reasons that still hold against current facts and goals. Hold a recommendation unless new facts or found errors change its basis; reverse only after a fresh-context check.

After agreement, stop for the maintainer only when: the goal or a required safeguard needs a scope change; a review budget, eval or cost cap is spent; or only they can clear an external, irreversible or credential block. Log other calls in the pull request; with none, in `mentat:build`'s final message.

Beyond messages skills require, message the maintainer only when something waits on them; one line for an unrequested commitment, or when they spoke and nothing waits.

Restate a repeated correction in one line, then follow it.

## Approval
The maintainer merges every pull request.

## What agents never do
Merge pull requests, turn on auto-merge, use `--admin`, or work around a merge refusal.

Create releases, deploy, publish, change secrets, run production migrations or destructive outside operations, beyond preparing them.

Commit, print or post secret values (such as tokens, keys, passwords and connection strings), or bring production credentials into a session. Exposed ones are reported to the maintainer at once, for rotation, not just deletion.

Push code to the default branch, force-push shared branches, or change repository settings.
