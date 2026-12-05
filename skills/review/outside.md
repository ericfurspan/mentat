# Outside review

Read this from `SKILL.md` when step 1 runs an outside review, and again after a compaction.

Run `mentat review --outside <N>` in parallel with `mentat review <N>` (or standalone when local already matches this head and spec, or after a same-head `MENTAT_REVIEWERS` change), with the same `--request` and `--require-ci` as `SKILL.md` step 1. It waits for CI on that head first, then runs each listed, available reviewer that did not implement the head's newest changes (one that did shows `builder`) (Discovery on Head 1, after a spec change, or for a reviewer that missed an earlier head; Scoped Verification on Heads 2 and 3, or full-diff fallback if history or the merge base moved), prints each reply and summary line, and posts one comment while the head has not moved. On resume, skip it when `mentat status` already shows an `outside:` comment on this head for the listed reviewers and, where `SKILL.md` "Spec" applies, the current spec, unless every finished result in it is `(not counted)` (its reviewer implemented the round); such a comment stands. Its exit codes:

- 0: no blocking findings (clean, non-blocking only, or none finished). Wait for `mentat review <N>` if still running, rerun as below, then follow `SKILL.md` step 2, its exit 1 bullet included.
- 2: blocking findings. Wait for `mentat review <N>` if still running, then sort all blocking findings together (`SKILL.md` step 3). With fixes and heads remaining (< 3), `SKILL.md` step 4 applies. When every blocking finding from both reviews is answered and nothing is pushed, that head may be Ready (`SKILL.md` "When the loop ends").
- 3 or 4: the head moved or CI did not pass; on 4 no reviewer ran, and on either nothing was posted. A moved head goes back to `SKILL.md` step 1 (any runner that already posted on the old head stays its record). Failing CI is `SKILL.md` step 2's exit 4, its budget check included.
- 6: outside reviewers are off, unknown or none is listed; nothing ran. Read `mentat reviewers` and go on as it says.
- 7: if this head already has matching outside coverage, act on that posted comment (`mentat status`); if the 3-head budget or same-head cap is spent, `stop.md` applies.
- 8: every listed reviewer implemented this head's round, or a named commit has no `mentat build-record` record; nothing ran or was posted, and it counts as run. Record that commit (`SKILL.md` step 1) and run it again; else `SKILL.md` step 2's exit 8 applies. A reviewer's skip for implementing the round, here or as a `builder` row, is not a weaker review.
- 9: the publish check held the comment, kept in a local file. Sort any blocking findings already printed, tell the maintainer in chat where the file is, and Ready says the result was held.
- 1: the run failed, its reason printed. Sort any blocking findings printed and rerun as below. With no rerun, or failing again, Ready names the reason as a weaker review when another review finished; if none did, `SKILL.md` step 2's exit 1 bullet applies.

Rerun: on exit 1 with no summary line (nothing ran), or on exit 0 or 1 when none finished and Local Claude has not completed on that head, run `mentat review --outside <N>` once more on that head.

A reviewer that is missing, signed out, refused, timed out or failed shows `<name>: did not finish (<why>)`. It never blocks and is not a pass, blocking findings it printed are sorted as `SKILL.md` step 3 says whatever the exit, and the final check names it. Beyond that rerun, a failed post or a not-finished reviewer is not run again to reach Ready.
