# After "Ready to merge: #N"

The session line is the last line `mentat:backlog` "Ending a session" gives.

## Hold

Until #N merges, when later work belongs in #N (a change the maintainer asks for in it, or one it should not merge without), push nothing yet. Rewrite #N's Status line to `Blocked: <reason>` (load `mentat:pr`), then reply, as `mentat:plan` "Decisions" says, with the first line "Hold #N (<item id>): <reason>" (no parentheses when #N has no item), saying in plain words whether a reviewed head remains in the 3-head budget, and end the turn. A hold the combined test gives goes in that test's message (`../build/helpers.md` "Combined test").

When they want the work in #N and it is still open, end its merge wait (`mentat:backlog` "Marking a wait"), implement it on #N's branch (`../build/helpers.md` "Briefs") and push. With fewer than 3 heads reviewed, set the Status line to `In review` and go to `mentat:review` step 1, through a new "Ready to merge: #N". With 3 or more, set it to `Not reviewed: review budget spent` and tell the maintainer the new head was not reviewed, with no new Ready line, ending with the session line. Otherwise restore #N's Status line and put the work on a new branch, in its own pull request.

No hold is needed for a question, after #N merged or closed, or for work apart from #N, which goes in its own pull request.

The session that asked a Hold records its answer, objections included (forwarded or not), and a session that hears an unasked objection at a close without merging records it, each as one decisions line on the item (`../backlog/records.md` "Decision lines").

## Closed without merging

End the item's merge wait and remove the wait mark when nothing else waits; its stage stays. In a `mentat:build` run, name each item held behind #N as left (`../build/SKILL.md` "Held items"), and resume pull requests blocked behind it that nothing else holds (`../build/helpers.md` "Blocked pull requests"), the run's final message carrying the session line. Say #N's branch is kept until the maintainer says to drop it, and end with the session line.

## Merged

When the maintainer says #N merged, or a wait reads it so (`../build/helpers.md` "After merge"), first read `mentat pr view <N> --json state`. While the read fails or shows #N not merged, say so in one line (a closed #N: that its branch is kept), then the session line, and change nothing; in a `mentat:build` run, pull requests blocked behind a closed #N still resume as above.

Once it shows #N merged: do any agent-run steps in the item's wait block, mark the item done (on GitHub, a split item's issue closed as `mentat:backlog`'s `github.md` says) unless another of its pull requests is still open, where it stays In Progress (either way ending #N's merge wait), run the repository's own post-merge steps (a Mentat plugin update, done or failed, stops nothing; show a failure as printed), and delete #N's branch and any clean worktree on it (`../build/helpers.md` "After merge"). Report in one line. In a `mentat:build` run with items or pull requests behind #N, go on in the same turn as `../build/SKILL.md` "Held items" says, the run's final message carrying the session line; otherwise end with the session line.
