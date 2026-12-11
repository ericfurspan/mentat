---
name: backlog
description: "Reads or changes the backlog: GitHub issues, or an external backlog AGENTS.md names. Use before filing, moving or reading an item."
user-invocable: false
---

The backlog is the external one AGENTS.md names, else the repository's GitHub issues. Every section applies to both unless it says otherwise; the adapter (`mentat-linear:linear`, or `github.md` in this skill's folder) maps each part to its tracker. With an external backlog the item is the change's only record and may hold private evidence; GitHub holds only pull requests. Only the main session touches the backlog. Read `records.md` before writing a public-safe record, an item's agent records or a reply, and again after a compaction or resume.

## Item shape

An item's description holds only these, in this order:

- An opening sentence, not a heading, of at most about 25 words: what the item is (bug, proposal, follow-up or question) and, once the session creates it or the maintainer agrees it, where the work came from (asked in chat, written by the maintainer, found by an agent, or proposed by an agent and agreed). It names no status the tracker shows, only "parked", that a parked item was agreed, and what the adapter says its tracker cannot show. Triage rewrites it when the item leaves the Inbox.
- The wait block, as its first heading, only while steps wait on the maintainer; then a "Decision for the maintainer" section while one is open (`mentat:plan` "Decisions").
- One `Now:` line: where the item stands and its next step, replaced in place. A hand-over record is that next step, written as `mentat-lead:lead` says.
- One links line.

The item's decisions lines, any longer current plan and its assumptions go in its agent records (`records.md`; GitHub issues: `github.md`). Evidence goes to an attachment or the pull request. No progress comments; once a pull request exists, progress is on it.

## Reaching the backlog

Reach an external backlog with the tracker's tools by the name AGENTS.md gives. Without them, say it is not connected here and plan no work in it; meanwhile only a change needing no spec (`mentat:plan` "No spec needed") may go ahead, recorded once it is back. Never file on GitHub instead.

## Stages

- Inbox: undecided, not triaged, the session's suggestions included; not an item yet (no type, no item shape, not in the order of agreed work). Triage (`/mentat-linear:triage`) settles it, or, with that module off, the maintainer in chat; the outcome (accept, close, merge, later) is written as the adapter says. Accepting keeps the entry as the item.
- Backlog: accepted, not committed; also a parked item (an agreed one keeps its spec and any wait and leaves the order of agreed work) and an item holding only a decision for the maintainer.
- Todo: committed, agreed with a spec. Only the maintainer's yes in `mentat:plan` commits an item and moves it from Backlog to Todo.
- In Progress: a branch or pull request exists.
- Done: ended, as done, canceled or duplicate.

## Marking a wait

Only agreed work waits on the maintainer: mark it waiting, wait block first. A decision for the maintainer that blocks an item's work also gets the mark, on any item. Remove the mark only when no wait or blocking decision remains. With an external backlog, "Ready to merge: #N" (`mentat:review`) starts a merge wait, marked as the adapter says, until #N merges or closes, or work resumes on #N after a hold. A review stop waiting on the maintainer marks the item waiting, its `Now:` line naming the stop, until they answer.

## Waits on the maintainer

A wait on a manual step goes at the top of its item, else right below its pull request's Status line, else in a new item: a heading saying it waits on the maintainer, then numbered steps, how many first. With the wait on an item, the pull request carries one line below its Status line saying the steps are on the backlog item, naming neither the workspace nor the item.

Each step is written as `records.md` "Wait steps" says.

The steps go in full in the last message of the turn that first leaves the wait (`mentat:plan` "Decisions"), saying the work waits on the maintainer; later turns repeat them only when asked.

## Ending a session

Every turn ending while the session holds a Ready, held or blocked pull request of its own first starts the wait `../build/helpers.md` "After merge" gives, where that applies, line or no line. In a session running `mentat-linear:triage`, `mentat:plan`, `mentat:build`, `mentat:review` or `mentat-lead:lead`, the turn that resolves the handoff ends with exactly one of these as its last line, once per turn:

- "Keep this session open until <event>.", naming each thing it waits for, while the session has a pull request of its own still open (Ready, held, blocked or not reviewed), a session it started with unfinished work, such as an open pull request, a question or a held item, an item it holds and will start itself, a branch or worktree it kept and listed for the maintainer's word, or a cleanup after a merge still pending, such as "Keep this session open until you merge PR #N (<item id>).", adding "and say so here" only where no such wait runs.
- "You can close or archive this session." otherwise.

No line on a turn ending with a question or giving a "Hold #N" line, while an implementer, review or test run of the session is still running, or with no Mentat skill running. Only the maintainer's chat gets it; agents keep their reply formats.

## Blocked-by links

Agreed work that cannot start until other items are done carries the tracker's blocked-by link to each, as the adapter says; any other wait, such as on a pull request, is named in the `Now:` line. Agreement writes the links with it, then reads them back; one still missing after one retry keeps the item out of Todo and is told to the maintainer. `Now:` writes and triage leave links unchanged.

Whether an item can start, read each blocker's status, read-only: met when every blocker ended done, and the item starts with no write; unmet while any is open ("waits on <id>"); dead when one ended canceled or duplicate (the item needs planning); unchecked when a read fails ("could not check its wait: <why>"). Any but met holds the item: not offered, implemented or named as next; a session walking the order reports it and goes on.

## The order of agreed work

The tracker's order, next first, read as the adapter says, without parked items.

## Where the spec lives

Where the adapter says; every skill that reads, writes or fingerprints a spec takes it from there. It is absent until agreement and stays byte for byte as agreed: only an agreed change of scope ("Agreement") updates it.

## Agreement

When the maintainer's final yes in `mentat:plan` passes `mentat spec check`, first, for a new idea (a `new-<slug>.md` draft), write the item's exact title as the draft's title line (`# <title>`, never published), create the item in the session's words under that title, unless a retry finds an open item with that exact title in the tracker, which is then the item, and at once rename that draft `<item id>.md`; then do this for each agreed item before its branch is cut. A retry reuses what an earlier try wrote and never writes it twice.

- Write the spec: the text `mentat spec check` printed, unchanged, in the existing spec where there is one (the adapter's `Spec` document or `## Spec` section), after the item's blocked-by links ("Blocked-by links"). Reviewers read it in public, so before writing it on either tracker, check that text against `records.md` "Public records": it names neither the workspace nor the item; text that fails goes back to the maintainer as a Change (`mentat:plan` step 5).
- Record the fingerprint: read the spec back from the tracker, which may re-serialize Markdown, save that body to a temporary file and run `mentat fingerprint <file>`, never on the text written. Record it, citing the agreement, in the agent records, with `; waits` after it, so the item waits in Todo; the maintainer's later word to implement it, to this session or a lead, or a typed start naming it, removes it. Record beside it, as its own record, the fingerprint shown with the final yes. Record both again whenever an agreed change of scope rewrites the spec.
- Scope triage merged into a Todo item joins the spec only once agreed through `mentat:plan`; if the item ends without that, it goes to the Inbox as one entry naming the item.
- Move the item to Todo on a first agreement, leaving its stage alone on a change of scope, In Progress when the branch exists and Done when the pull request merges. Link the pull request from the item.

## Titles

When the agreed spec, or a not-agreed item's plan, changes so the title no longer says what the item does, the same write rewrites the title, keeping its identifier.

## Filing

- File only a change the maintainer would recognize on its own, usually one pull request, after a search finds no open item tracking it. Part of an open item's work goes in its plan or pull request. One review or audit is one entry listing its findings; a remark is a comment on its item.
- Unasked work and an idea the maintainer raises mid-task go to the Inbox; a found defect and the maintainer's explicit request to file go to Backlog. None goes through `mentat:plan`; the request in hand does.

## Reading an item

Before reading an item to plan, triage or implement it, or to record an answer on it, read it in full as the adapter says: the description, the spec and every comment it lists, inline comments with the text they quote and replies included, from every page, without downloading attachments. A read to plan an item also reads the decisions lines of each item whose work moved to it, as the item names it. If the read is incomplete, say so and ask no decision on that item: `mentat:plan` takes it no further. A session that plans or implements the item asks each open decision for the maintainer before relying on it. A listing reads only what it names.

The maintainer is who the adapter names. A comment this session wrote, or one in a record shape these skills define (the agent records comment, answer replies, and the older spec fingerprint, advice, assumptions list, second-opinion settlement and plan check record comments and an older comment copying a hand-made item's original text), is not theirs; text of unclear authorship is context. Their comment that asks or objects is open until an answer reply answers it, they answer or withdraw it, or its thread is resolved; a later one in that thread opens it again.

An open comment that bears on a decision the session asks is named in that question, which answers it with the facts looked up first; when it objects to the options, they are revised or the question says why they stand. One that bears on none is answered directly where the skill may write, with an answer reply (`records.md` "Answer replies"), and named in one line of the session's report.

## Tracker: Linear

Where AGENTS.md names a Linear project, load `mentat-linear:linear` before any Linear action, and again after a compaction or resume. When it is not available, say the `mentat-linear` module is off and go on as "Reaching the backlog" says.

## Tracker: GitHub issues

Where AGENTS.md names no external backlog, read `github.md` before any backlog action, and again after a compaction or resume.
