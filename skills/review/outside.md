# Outside review

Run `mentat review --outside <N>` in parallel with `mentat review <N>`, or alone when the local review already matches this head and spec or after a same-head `MENTAT_REVIEWERS` change, with the same `--request` and `--require-ci`. It runs each listed, available reviewer that did not implement the head's newest changes and posts one comment. On resume, skip it when `mentat status` shows an `outside:` comment on this head for the listed reviewers and current spec, unless every finished result in it is `(not counted)`. Its exits:

- 0: no blocking findings. Wait for `mentat review <N>`, rerun as below if needed, then follow `SKILL.md` step 2.
- 2: blocking findings. Wait for `mentat review <N>`, then `SKILL.md` steps 3 and 4.
- 3 or 4: the head moved or CI did not pass; nothing was posted. As `SKILL.md` step 2 says.
- 6: outside reviewers are off, unknown or none is listed. Read `mentat reviewers` and go on as it says.
- 7: as `SKILL.md` step 2's exit 7.
- 8: every listed reviewer implemented this round, or a commit has no `mentat build-record` record; it counts as run, and `SKILL.md` step 2's exit 8 applies. Skipping a reviewer that implemented the round is not a weaker review.
- 9: the publish check held the comment in a local file. Sort any blocking findings printed, tell the maintainer where the file is, and Ready says the result was held.
- 1: the run failed, its reason printed. Sort any blocking findings printed and rerun as below. Failing again, Ready names the reason as a weaker review when another review finished; if none did, `SKILL.md` step 2's exit 1 applies.

Rerun `mentat review --outside <N>` once on that head on exit 1 with no summary line, or on exit 0 or 1 when no reviewer finished and Local Claude has not completed on the head.

A reviewer that is missing, signed out, refused, timed out or failed never blocks and is not a pass; sort any blocking findings it printed, and the final check names it. Beyond that rerun, nothing is run again to reach Ready.
