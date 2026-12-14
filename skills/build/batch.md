# Batches

Read this file when the run has more than one item, a held item, a blocked pull request, or two or more Ready-candidate heads (one item over several pull requests included). A run with none of these needs only `helpers.md`.

## Needs an earlier item

Remove the worktree as `helpers.md` "Worktree" says. When the branch has no commit beyond origin's default branch, delete it with `git branch -D <branch>`, set the item back to Todo and hold it behind that item ("Held items"). Otherwise keep the branch and any worktree as unfinished, name them to the maintainer and hold the item; once that item merges, the item goes on with this branch, and the implementer first merges origin's default branch in, as "Blocked pull requests" says.

## Held items

A held item stays in the queue, and the final message names it with what it waits on. When the maintainer says in this session that what it waits on merged, or this session's wait reads it merged (`helpers.md` "After merge"), and `../review/after-ready.md` has done the after-merge steps, resume `SKILL.md` step 5 for held items in queue order and resume blocked pull requests ("Blocked pull requests"), ending with a new final message whose Ready lines get their own push.

Nothing starts or resumes on a merge only the recovery read found, one a wait read after a compaction or resume since it started, or one the agents' own account (`mentat api user`) made, without the maintainer's word in this session; name what would go on instead. An item leaves the queue, named, when the maintainer says not to start it, its fingerprint changed, or what it waits on closed without merging; it is implemented when they ask. When this session cannot tell from its own record, or a hand-over record, which items it held, none starts.

## Combined test

In the session that ran the run, right before a message that would give Ready lines, test the candidates (heads `../review/ready-gate.md` marked eligible) together with the run's other open Ready pull requests, when they number two or more. With fewer, `helpers.md` "Before Ready lines" applies instead.

1. Inputs: fetch origin and take its default branch's commit as the base, then the run's open Ready heads in Ready order, then the candidates in queue order. A candidate whose head moved (`mentat pr view <N> --json state,headRefOid`) goes back to `mentat:review`; a pull request no longer open leaves.
2. Run `mentat worktree merge <base> <head>...` in this checkout (a host making no worktree: `mentat-git combine --agent <your name> <base> <head>...`, its worktree removed with `mentat-git remove <path> --agent <your name>`). Exit 2 or 64, or combine's 1, is a blocker: no Ready lines; tell the maintainer what it printed.
3. Run the test command on the combined commit as `helpers.md` "Testing" says. Where AGENTS.md says it does not run locally, skip this and say only merges were checked. On a failure that is not a flake, merge the heads onto the base one at a time to find the first that fails, and test that head on the base alone.
4. Outcomes, after which any head set aside leaves the set and steps 1 to 4 run again on the rest before any Ready line:
   - A candidate that conflicts or fails on the base alone: no Ready line; its next round fixes it as a CI failure is fixed (`mentat:review` step 2's exit 4), a conflict by merging origin's default branch in ("Blocked pull requests").
   - A candidate that conflicts or fails only with earlier heads: blocked behind their pull requests ("Blocked pull requests").
   - An already-Ready pull request that now conflicts or fails: the Hold question for it (`../review/after-ready.md`) in the same message, which then has no session line.
   - The base alone fails: the other candidates get Ready lines only after step 5 and its `../review/ready-gate.md` step 2 pass, and the message says the combined test could not run.
   - The combined commit fails but no single head does: no Ready lines now; tell the maintainer which test failed.
5. Fetch and check that the base and every head are unchanged, else start again; then run `../review/ready-gate.md` step 2 on each passing head before writing its Status line, merge wait or Ready line.
6. Each pull request tested gets a Test plan line naming the base and heads (`mentat:pr`).

Ready pull requests are not tested again when others merge or the default branch moves.

## Blocked pull requests

A pull request the combined test blocks gets the Status line `Blocked: waits on #M, #K (conflict|failing test)` (load `mentat:pr`); its item stays In Progress with no merge wait. Maintainer comments on it are handled as in review, with no hold.

Only the session holding it resumes it, once each pull request it waits on is read merged (`helpers.md` "After merge") or closed and none is still open. Fetch origin. When the default branch has commits the branch lacks and `mentat status <N>` shows 3 or more reviewed heads, stop as `../review/stop.md` "Review budget" says. Otherwise an implementer merges origin's default branch in with `git merge` (a host making no worktree: `mentat-git merge <path> --agent <your name> --head <head>`, then the line it prints; either failing is a blocker), never a rebase, resolving conflicts and fixing a failing test. Test, push, set the Status line to `In review` and go on from `mentat:review` step 1. With nothing to take in, go straight to its Ready line through `helpers.md` "Before Ready lines".
