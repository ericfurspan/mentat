# Records

## Public records

- Records on GitHub give what the maintainer asked and a decision's question and chosen answer in the session's words, labeled as its summary, never quoting the chat.
- They hold only what the work needs: no other private repositories or projects by name (`owner/repo#N` is for public ones), and none of the maintainer's account, billing or subscription details, local paths, session links or personal context. Where the work depends on one, they say it in general terms.

## Agent records

On an external tracker, each agent record posts as its own append-only event comment. With GitHub issues, an item keeps its agent records in one comment whose first line is `Agent records`, edited in place (`github.md`). Fingerprints and assumptions are public-safe; settlements may hold private evidence but no local path, secret or log path (GitHub issues hold none, so there the whole comment is public-safe). Each record uses its label:

- `Spec fingerprint: <12 hex>`, citing the agreement (`SKILL.md` "Agreement"); an older record's `; build: now` after it is read as the fingerprint alone, and `; build: later` as `; waits` for a brief. Older `Agreed by default: nothing was open for the maintainer`, written by the orchestrator Mentat used to have; it is never read as the maintainer's answer. That line stays until the maintainer's final yes that re-records the fingerprint removes it.
- `Approved fingerprint: <12 hex>`, the fingerprint shown with the maintainer's final yes (`SKILL.md` "Agreement").
- `Spec document: <id>`, when the adapter keeps the spec in a document.
- `Material assumptions:` and the list ("Assumptions").
- `Decisions:` one line per answered decision or call made without the maintainer: question, answer, date and unchosen options ("Decision lines").
- `Plan:` a current plan longer than the item's next step (`SKILL.md` "Item shape").

On external trackers, updates post new comments; readers take the latest `Spec fingerprint:`, `Approved fingerprint:`, `Spec document:`, `Material assumptions:`, and `Plan:` plus all `Decisions:` comments. On GitHub, later records patch the comment via `mentat api --method PATCH repos/<owner>/<repo>/issues/comments/<id> -F body=@<file>`. Readers fall back to older `Agent records` or separate legacy comments ("Older items").

## Older items

Readers accept existing `Agent records` and separate legacy comments (`Spec fingerprint: ...`, `Material assumptions: ...`, `Spec document: <id>`), taking the newest of each. Older plan check, second opinion and advice comments stay as they are.

## Decision lines

Each skill that records on an item the maintainer's answer, or a call it settled without them marked "made without the maintainer", writes its decisions line as an append-only `Decisions:` comment on external trackers (with GitHub issues, in the body's `## Decisions`), except a triage outcome, recorded as triage and the adapter say. A line is never rewritten except to correct it; evidence it needs goes to an attachment or the pull request (with GitHub issues, one comment, as `github.md` says), and the line points to it. A line recording the maintainer's own answer takes its decision out of any open decision section, and when it blocked the item's work, the same writer removes the wait mark (`SKILL.md` "Marking a wait").

An objection of the maintainer's to an item's design, plan or pull request (`../review/after-ready.md`) is recorded the same way, as one decisions line: each objection its own clause saying what they object to, one phrased as a question included, and never a reviewer's or the session's own reasons in their place. With GitHub issues it is in the session's words, as `records.md` says.

An option the maintainer did not choose in answering a decision is not by itself an objection; an objection recorded as the paragraph above says stays one, with or without a reason.

A decisions line or agreement record for a forwarded answer (`../build/forwarding.md`) says this session's starter forwarded it word for word; an external tracker's may name that session; GitHub records say only "forwarded by its starter".

## Assumptions

An assumption the spec rests on, unchecked, never goes in the spec, and leaves the spec's shape, its limits and the review criteria unchanged. At agreement (`SKILL.md` "Agreement"), those still standing are written in the agent records in this shape, with none written when none stand:

```
Material assumptions:
- <assumption>; state: <unchecked|holds|false>; evidence: <one line>
```

When a state changes, a report from an implementer included, the main session replaces the whole list before the next brief, which carries it as `../build/helpers.md` "Briefs" says.

A disproof that changes scope, cost or risk, or would change a numbered requirement, reaches them in chat as the scope question and, until answered, is recorded as a decision for the maintainer that blocks the item's work; an agreed change rewrites the spec and records its fingerprint (`SKILL.md` "Agreement"). Any other disproof changes only how the work meets and tests the requirements.

## Wait steps

Each step of a wait on the maintainer (`SKILL.md` "Waits on the maintainer") is one line naming where it runs, a web page or an app and folder in terms "Public records" allows, never a worktree or branch copy. A step whose result a later one needs says what the maintainer should see. Each command or text to paste sits complete in its own fenced block, with real, non-secret values and no placeholder; each setting is named as its page labels it, with its exact value. Steps are written in full, never pointing elsewhere. Each step, or group of steps with one purpose, says what it is for. Each page, label or setting a step names, and what it says the maintainer will see there, is checked when the step is written: on the live page where the session can open it, else in the vendor's current docs, never from a spec or earlier record alone; the step cites that source. A detail no source confirms is left out: the step gives its goal without it, or asks the maintainer for the information it was after. The last line, `Ends when: <the result that shows it is done>`, is the wait's only overall pass.

## Answer replies

A reply answering open maintainer comments (`SKILL.md` "Reading an item") opens with the line `Answer to open comments:`, then names each comment and its answer and any recorded decision, in the session's words, saying what remains open. It goes where the adapter says. A stopped or unanswered question posts nothing, and a skill that forbids writes, `mentat-lead:grill` included, leaves the reply to the skill that records the answer.

## Attached files

Upload each file from disk as the adapter says (`mentat-linear:linear` "Agent records"); when that fails, the record says the file was not attached and the file stays where it is.
