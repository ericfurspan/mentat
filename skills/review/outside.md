# Outside review

Read this from `SKILL.md` when step 3 runs an outside review, and again after a compaction.

Run `mentat review --outside <N>` with the same `--request` and `--require-ci` as `SKILL.md` step 1. It waits for CI on that head first, then runs each listed, available reviewer, prints each reply and summary line, and posts one comment while the head has not moved. On resume, run it only when the sort of the head's blocking findings (Review details) leaves nothing to push and no `outside:` field is posted on this head for the listed reviewers and, where `SKILL.md` "Spec" applies, the current spec; such a field stands. Its exit codes:

- 0: no blocking findings (clean, non-blocking only, or none finished). Read `stop.md`, then go to `SKILL.md` "When the loop ends".
- 2: blocking findings. Sort them as `SKILL.md` step 3 says. With fixes and heads remaining (< 3), `SKILL.md` step 4 pushes them, Claude's next review runs, and the outside review runs again on the next head step 3 gives it. When every blocking finding from both reviews is answered and nothing is pushed, that head may be Ready (`SKILL.md` "When the loop ends").
- 3 or 4: the head moved or CI did not pass; on 4 no reviewer ran, and on either nothing was posted. A moved head goes back to `SKILL.md` step 1. Failing CI is `SKILL.md` step 2's exit 4, its budget check included (after a rerun, no new local review).
- 6: outside reviewers are off, unknown or none is listed; nothing ran. Read `mentat reviewers` and go on as it says.
- 7: if this head already has matching outside coverage, act on that posted comment (`mentat status`); if the 3-head budget or same-head cap is spent, `stop.md` applies.
- 8: Claude's latest review of that head is missing or incomplete; nothing ran. Go by that review: `SKILL.md` step 1 for a missing one, `SKILL.md` step 2's exit 1 for an incomplete one.
- 9: the publish check held the comment, kept in a local file. Sort any blocking findings already printed, tell the maintainer in chat where the file is, and Ready says the result was held.
- 1: the run failed, its reason printed. Sort any blocking findings printed. With no summary line (nothing ran), run it once more on that head; else, or failing again, Ready names the reason as a weaker review.

A reviewer that is missing, signed out, refused, timed out or failed shows `<name>: did not finish (<why>)`. It never blocks and is not a pass, blocking findings it printed are sorted as `SKILL.md` step 3 says whatever the exit, and the final check names it. A failed post or a not-finished reviewer is not run again to reach Ready.
