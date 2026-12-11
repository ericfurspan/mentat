# Review stop

## Goal evidence

When findings, or a disproved assumption in the item's records (`../backlog/records.md` "Assumptions"), show the change cannot meet its goal or a required safeguard without a scope change, stop at once: set the Status line to `Blocked: <why>` (load `mentat:pr`), mark the item waiting (`mentat:backlog` "Marking a wait"), push nothing, and ask "The question".

## The question

One decision, asked as `rules.md` "What goes to the maintainer" says: shrink or close, recommending a shrink when a scope change can still meet the goal.

- Shrink: draft the scope change as `mentat:plan` step 3 says and take it through its steps 5 and 6; never rewrite the spec yourself. Its implementation is reviewed within the 3-head budget.
- Close: the pull request closes without merging, its branch is kept and its item is canceled. A close, here or at the review budget, happens only on the maintainer's words given after that head ended. The turn that closes says the branch is kept until the maintainer says to drop it and ends with the line `mentat:backlog` "Ending a session" gives.

## Review budget

When the third head finishes with nothing left to push, no failing check, the current spec covered (`spec: matches` where `mentat:review` "Spec" applies), no maintainer request left undone, and, where outside reviewers run, its outside review attempted or exited 8, go to the final check.

Otherwise, when the 3-head budget or the 2-per-head cap stops a needed review (an exit 7 included), push nothing more and never close the pull request yourself:

- Set the Status line (load `mentat:pr`) to `Not reviewed: <why>` when no finished review covers the head and current spec, or a needed outside review could not run; else `Blocked: review budget spent (3 of 3 heads)`.
- Mark the item waiting (`mentat:backlog` "Marking a wait").
- Tell the maintainer each remaining blocking finding, failing check or unmet request, and why the loop did not converge, with no routine raise option, ending with the line `mentat:backlog` "Ending a session" gives.

## Durable pause

Each stop that asks the maintainer, and each budget-spent stop, gets one Review details line (`mentat:pr`) with the head, the pending blocking findings and the answer, `pending` until given. A resumed session reads it before fixing or calling Ready. The session that asked or reported the stop records the reply in that line and on the item as a decisions line (`mentat:backlog` "Item shape"), forwarded or not, and ends the stop's wait (`mentat:backlog` "Marking a wait"); a manual-step wait ends only at its `Ends when` result.
