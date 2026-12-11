# Records

## Public records

- Records on GitHub give what the maintainer asked, and a decision's question and chosen answer, in the session's words as its summary, never quoting the chat.
- They name no private repository or project (`owner/repo#N` is for public ones) and hold none of the maintainer's account, billing or subscription details, local paths, session links or personal context; where the work depends on one, say it in general terms.

## Agent records

On an external tracker, each agent record is its own append-only comment, and readers take the newest of each label (all `Decisions:` lines). With GitHub issues, one comment whose first line is `Agent records` holds them, edited in place with `mentat api --method PATCH repos/<owner>/<repo>/issues/comments/<id> -F body=@<file>` (`github.md`). Records hold no local path, secret or log path; on GitHub the whole comment is public-safe. The labels:

- `Spec fingerprint: <12 hex>`, citing the agreement (`SKILL.md` "Agreement"), with `; waits` while the item waits to be started. An older `; build: now` is read as the fingerprint alone and `; build: later` as `; waits`.
- `Approved fingerprint: <12 hex>`, the fingerprint shown with the maintainer's final yes.
- `Spec document: <id>`, when the adapter keeps the spec in a document.
- `Material assumptions:` and the list ("Assumptions").
- `Decisions:` one line per answered decision or call made without the maintainer ("Decision lines").
- `Plan:` a current plan longer than the item's `Now:` line.

An older `Agreed by default: nothing was open for the maintainer` line is never read as the maintainer's answer; the maintainer's final yes that re-records the fingerprint removes it.

## Older items

Readers accept older `Agent records` comments and separate legacy comments (`Spec fingerprint: ...`, `Material assumptions: ...`, `Spec document: <id>`), taking the newest of each. Older plan check, second opinion and advice comments stay as they are.

## Decision lines

A decisions line records the maintainer's answer, or a call made without them marked "made without the maintainer": question, answer, date and unchosen options. On external trackers it is an append-only `Decisions:` comment; with GitHub issues, a line in the body's `## Decisions`. Triage outcomes are recorded as triage and the adapter say. A line is only rewritten to correct it; evidence goes to an attachment or the pull request, and the line points to it. A line recording the maintainer's answer removes its decision from any open decision section, and the wait mark when it blocked the work (`SKILL.md` "Marking a wait").

An objection of the maintainer's to an item's design, plan or pull request is one decisions line, each objection its own clause in their terms (a question included), never replaced by a reviewer's or the session's reasons. An option they did not choose is not by itself an objection.

A line or agreement record for a forwarded answer (`../build/forwarding.md`) says the session's starter forwarded it word for word; GitHub records say only "forwarded by its starter".

## Assumptions

An unchecked assumption the spec rests on never goes in the spec. At agreement, those still standing are written in the agent records, none when none stand:

```
Material assumptions:
- <assumption>; state: <unchecked|holds|false>; evidence: <one line>
```

When a state changes, the main session replaces the whole list before the next brief. A disproof that changes scope, cost, risk or a numbered requirement goes to the maintainer as a scope question and, until answered, is a decision for the maintainer that blocks the item; an agreed change rewrites the spec and records its fingerprint. Any other disproof changes only how the work is done and tested.

## Wait steps

Each step of a wait on the maintainer is one line saying where it runs (a web page, or an app and folder, in public-safe terms, never a worktree) and what it is for. A command or text to paste sits complete in its own fenced block with real, non-secret values; a setting is named as its page labels it, with its exact value; a step whose result a later one needs says what they should see. Check each page, label and setting against the live page or the vendor's current docs and cite the source; leave out what no source confirms. The last line, `Ends when: <the result that shows it is done>`, is the wait's only overall pass.

## Answer replies

A reply answering open maintainer comments (`SKILL.md` "Reading an item") opens with `Answer to open comments:`, then names each comment, its answer and any recorded decision, in the session's words, and what remains open. It goes where the adapter says. A skill that forbids writes, `mentat-lead:grill` included, leaves the reply to the skill that records the answer.

## Attached files

Upload each file from disk as the adapter says (`mentat-linear:linear` "Agent records"); when that fails, the record says the file was not attached.
