# Review stop

Read this at the end of every reviewed head, on resume and after a compaction, from `mentat:review`.

Once "Ready to merge: #N" was given, `after-ready.md` applies instead.

## Goal evidence

At any head (1 to 3), when findings or a disproved assumption still open in the item's recorded assumptions (`../backlog/records.md` "Assumptions") show the change cannot meet its goal or a required safeguard without a scope change, stop at once: rewrite the Status line with the state `Blocked: <why>` (Skill tool, `mentat:pr`), mark the item waiting (`mentat:backlog` "Marking a wait"), push nothing and commission no fixes, and ask "The question" below. Cutting a numbered requirement from an agreed spec stays the maintainer's call. Advice already considered is not reopened.

## The question

One decision, asked as `rules.md` "What goes to the maintainer" says: shrink or close. Recommend a shrink when a scope change can meet the goal, else a close. Each option says what it does in a few words; the session follows its full effects:

- Shrink: asks the scope change as one question, then rewrites the spec and records its fingerprint (`mentat:backlog` "Agreement"). This is how a disproved assumption changes scope. Its new implementation needs a review within the 3-head budget.
- Close: the answer says the pull request closes without merging, nothing in it merges unless it is reopened, its branch is kept and its item is canceled. A close, here or at the review budget, is carried out only from the maintainer's words given after that head ended: their answer to the question, or their own word to close given unprompted after it. The turn that carries out a close says its branch is kept until the maintainer says to drop it and ends with the last line `mentat:backlog` "Ending a session" gives.

## Review budget

The budget is fixed at 3 distinct reviewed heads per pull request (`mentat:review` "Hard stop"). Where outside reviewers run on the third head, this check waits for both in-flight runners and applies to both reviews' findings.

When `mentat review` or `mentat review --outside` exits 7 because this head already has matching coverage (a completed review for the current spec and, for outside, the listed reviewers), resume from that posted comment rather than stopping for the budget.

When the third head finishes `clean` or `non-blocking only` (or every blocking finding is answered per `findings.md` and nothing needs a push), has no failing check (CI or combined test), covers the current spec (where `mentat:review` "Spec" applies, `mentat status <N> --request <file>` shows `spec: matches`), leaves no maintainer request unimplemented, and, where outside reviewers run, has its outside review attempted for the listed reviewers and current spec, or exited 8 (every listed reviewer implemented the round) (`spec matches` when `--request` applies; a reviewer that did not finish still goes to Ready as a weaker review per `mentat:review` "Final check"), the head goes to the final check ("Ready").

Otherwise, when the 3-head budget or the 2-per-head cap stops a needed review (including an exit 7 for an exhausted budget or cap), push no further fix and never auto-close the pull request:
- Rewrite the Status line (Skill tool, `mentat:pr`) to `Not reviewed: <why>` when no review of the head finished, its latest finished review did not cover the current spec, or an outside review needed for the current spec or reviewer list could not run, else `Blocked: review budget spent (3 of 3 heads)`.
- Keep the pull request open and mark the item waiting (`mentat:backlog` "Marking a wait").
- Tell the maintainer, reporting each remaining blocking finding (or failing check, unimplemented maintainer request, or why the review was `Not reviewed`) and why the loop did not converge (for example a fix regression, spec ambiguity, or a pull request that should be split or re-scoped), with no routine raise option, ending with the last line `mentat:backlog` "Ending a session" gives.

## Durable pause

Each stop that asks the maintainer and each budget-spent stop gets one Review details line (`mentat:pr`) recording the head, the pending blocking findings and the answer, `pending` until given. A resumed session reads it before fixing or announcing Ready. The session that has the pull request records the answer in that Review details line; the session the maintainer answered in records it on the backlog item as their decision (`mentat:backlog` "Item shape"), and ends the stop's wait (`mentat:backlog` "Marking a wait").
