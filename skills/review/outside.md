# Outside review

Run `mentat review --outside <N>` alone or in parallel with `mentat review <N>`, with the same `--request` and `--require-ci`. It runs the first listed, available reviewer that did not implement the head's newest changes, and when that one stops at its usage quota, the next such one in its place, in the same run, except on a change to a path on its security-sensitive list (access, tokens, sandbox), which takes its reviewers from the security list when the settings file sets one; it prints which rule chose and posts one comment. Add `--all` for every such reviewer on a change to access (who can push, merge or skip checks), tokens and credentials, or the sandbox that the path list misses, and to the `mentat-git review --outside <N> --agent <your name>` step too where a host makes no worktree or `mentat` names that step. On resume, skip it when `mentat status`'s `outside:` on this head and current spec, which combines its comments there, shows a finished result not `(not counted)` for each reviewer it chose, or for one with `quota` for each other; a rerun runs only the chosen reviewers still missing. Its exits:

- 0: no blocking findings (some reviewers may not have finished). Wait for any running `mentat review <N>`, then follow `SKILL.md` step 2; with no reviewer finished, it is a failed run, as exit 1.
- 2: blocking findings. Wait for any running `mentat review <N>`, then `SKILL.md` steps 3 and 4.
- 3 or 4: the head moved or CI did not pass; nothing was posted. As `SKILL.md` step 2 says.
- 6: outside reviewers are off, unknown or none is listed. Read `mentat reviewers` and go on as it says.
- 7: as `SKILL.md` step 2's exit 7.
- 8: every listed reviewer implemented this round, or a commit has no `mentat build-record` record; it counts as run, and `SKILL.md` step 2's exit 8 applies. Skipping a reviewer that implemented the round is not a weaker review.
- 9: the publish check held the comment in a local file. Sort any blocking findings printed, tell the maintainer where the file is, and Ready says the result was held.
- 1: the run failed, its reason printed. Sort any blocking findings printed; whether to retry is `SKILL.md` step 2's exit 1. Ready names the reason as a weaker review when another review finished.

A reviewer that is missing, signed out, refused, timed out or failed never blocks and is not a pass; sort any blocking findings it printed, and the final check names it.

A reviewer that ran out of usage shows `quota`. When every reviewer it ran shows `quota`, run `mentat review <N>` once as the fallback, after it: with the fallback model set, it reviews the head on that model, a weaker review the Ready message names; else, or when it may not count there, it exits 8. With no review counted, stop `Not reviewed: <reviewer> out of usage`.
