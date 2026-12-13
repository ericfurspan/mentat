# Implementers

## Briefs

The implementer is the plugin's `agents/builder.md` (in Claude Code, `mentat:builder`; on a host loading no agent files, a fresh agent with its body and tools). Right before each call, run `printenv MENTAT_BUILDER_MODEL` (never the whole environment) and pass its value as the call's model, none when it is empty.

A brief names the branch, the session's own checkout and the main checkout, the AGENTS.md files that apply, what to change and what to leave alone, how the result will be checked, the test command, and any existing design the change must keep. For an item, it carries the current assumptions list from its agent records (`../backlog/records.md` "Assumptions"). An item's first brief names the unmerged earlier queued items and tells the implementer to stop and report before committing if its work needs one ("Needs an earlier item").

Fix a problem at the cause the evidence supports, checking related cases in proportion; with the cause unknown, find it first. Follow a correction within the agreed scope at once. Settle an outcome the spec leaves open and log it as `SKILL.md` step 4 says; a change of scope, or a decision the spec or the maintainer reserved, goes to them as one question before that part is implemented.

## Worktree

Make the item's branch with `mentat worktree branch <branch>` (exits: `SKILL.md` step 5); it carries the item id as the adapter says. Each implementer runs in a worktree the host makes, switches to the branch and reports its absolute path, `<path>` below; a host making no worktree uses the path `mentat-git worktree` prints, with `--resume` for a branch this session holds.

The main session never changes directory into a worktree; it uses `git -C <path>`. Once the round is finished and `git -C <path> status --porcelain` prints nothing, take `<head>` from `git -C <path> rev-parse HEAD`, test it ("Testing"), and push it with `git -C <path> push origin <head>:refs/heads/<branch>` (a host making no worktree: `mentat-git push <path> --agent <your name> --head <head>`). Then remove the worktree with `git worktree remove <path>` (a host making no worktree: `mentat-git remove <path> --agent <your name>`), never `--force`; a refused removal keeps it, listed as unfinished.

Before a head is reviewed, `mentat build-record <N> --head <head> [--model <id>] [--effort <level>] <name>...` records who made its new commits, with the implementer's model and effort when known (`mentat:review` step 1): `claude` or the implementing model's reviewer name for implementer rounds, an outside agent's own name for its commits, and `maintainer` for commits on a head this session did not push, unless a hand-over record names their maker. For a head this session did not push, `<head>` is the full id `mentat pr view <N> --json headRefOid` gives.

## One implementer per branch

A pull request has one implementer at a time, each round a fresh one started in the background. The main checkout is the parent of `git rev-parse --path-format=absolute --git-common-dir`. When an implementer ends, run the main-checkout check.

A round is finished only when its report says the work is done and committed. A report that it needs an earlier item's change goes as "Needs an earlier item" says. Any other report, or none, leaves the round unfinished: nothing of it is tested, pushed or reviewed, and it goes on as "Unfinished" says (with no worktree, as "Recovery" says). Only a stop the session cannot resolve, such as one needing a change of scope, goes to the maintainer, its worktree kept as it is until they answer.

## Needs an earlier item

Remove the worktree as "Worktree" says. When the branch has no commit beyond origin's default branch, delete it with `git branch -D <branch>`, set the item back to Todo and hold it behind that item (`SKILL.md` "Held items"). Otherwise keep the branch and any worktree as unfinished, name them to the maintainer and hold the item; once that item merges, the item goes on with this branch, and the implementer first merges origin's default branch in, as "Blocked pull requests" says.

## Main-checkout check

Before each brief, run `mentat worktree snapshot` for the main checkout, and `mentat worktree snapshot <checkout>` for the session's own when it differs, keeping each line. Exit 2 or 64: start no implementer and tell the maintainer what it printed. After the implementer reports, run `mentat worktree verify "<line>" [<checkout>]` with each line. Exit 0: unchanged; when it says the snapshot's checkout was not clean, the final message calls the check weaker. Exit 1, 2 or 64: start no further implementer, change nothing in either checkout, and tell the maintainer the paths and what it printed.

## Testing

Before pushing, test the commit with a clean working tree yourself, not trusting the implementer's report, unless the repository's AGENTS.md says CI runs the test command on every pull request. Then CI is that run, except that after CI fails on the branch the next commit is tested before it is pushed, and a head with no CI runs is tested before any review of it counts. Test in a worktree outside every checkout: `git worktree add --detach <temporary path> <commit>`, the test command there with its output saved outside it, then `git worktree remove <temporary path>`.

## Combined test

In the session that ran the run, right before a message that would give Ready lines, test the candidates (heads `../review/ready-gate.md` marked eligible) together with the run's other open Ready pull requests, when they number two or more. With fewer, nothing extra runs, and the candidate passes once step 1's read finds its pull request open at that same head. A candidate gets its Ready state, merge wait and Ready line only after it passes.

1. Inputs: fetch origin and take its default branch's commit as the base, then the run's open Ready heads in Ready order, then the candidates in queue order. A candidate whose head moved (`mentat pr view <N> --json state,headRefOid`) goes back to `mentat:review`; a pull request no longer open leaves.
2. Run `mentat worktree merge <base> <head>...` in this checkout (a host making no worktree: `mentat-git combine --agent <your name> <base> <head>...`, its worktree removed with `mentat-git remove <path> --agent <your name>`). Exit 2 or 64, or combine's 1, is a blocker: no Ready lines; tell the maintainer what it printed.
3. Run the test command on the combined commit as "Testing" says. Where AGENTS.md says it does not run locally, skip this and say only merges were checked. On a failure that is not a flake, merge the heads onto the base one at a time to find the first that fails, and test that head on the base alone.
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

Only the session holding it resumes it, once each pull request it waits on is read merged ("After merge") or closed and none is still open. Fetch origin. When the default branch has commits the branch lacks and `mentat status <N>` shows 3 or more reviewed heads, stop as `../review/stop.md` "Review budget" says. Otherwise an implementer merges origin's default branch in with `git merge` (a host making no worktree: `mentat-git merge <path> --agent <your name> --head <head>`, then the line it prints; either failing is a blocker), never a rebase, resolving conflicts and fixing a failing test. Test, push, set the Status line to `In review` and go on from `mentat:review` step 1. With nothing to take in, go straight to its Ready line through "Combined test".

## Recovery

Before any other step after a compaction or resume, or after a take-over's plan-usage read, find this session's work by its items' branches, not worktree paths: its queue, the item it agreed, items it took over, and branches it kept under "Needs an earlier item". For each, first read its item's `Now:` line (the stop below applies), then `git worktree list --porcelain`, the worktree's state (`git -C <path> status --porcelain`, commits not on origin), its pull request (`mentat pr list --head <branch> --state all --json number,state,headRefOid,body`) with `mentat status <N>` when open, and its item's stage.

Wait for an implementer the host's subagent list still shows running; if that list cannot be read, wait and tell the maintainer. A round this session started and did not finish, by its own record, or an item's first round with no pull request and no commits, is unfinished: handle its worktree as "Unfinished", or with none, brief a fresh implementer, told the earlier one stopped. Where the record cannot tell, change nothing on that branch and tell the maintainer. With no unfinished round, remove a clean, pushed worktree as "Worktree" says; a `Blocked: waits on ...` pull request stays blocked; anything else goes on from its step (review, a wait on the maintainer, or after merge as `SKILL.md` "Held items" limits, skipping steps already done). A combined test whose Ready lines were not given runs again. Other worktrees are left to "After merge" and listed.

An item taken over (`mentat-lead:lead` "Taking over") is this session's own: its hand-over record stands for this session's record, its branch is no lock against it, and its rounds, kept branches, held place, blocked or Ready pull request, waits and after-merge steps are this session's, in the tracker's order. A pull request the take-over read found merged gets `../review/after-ready.md`'s after-merge steps, starting no held item; one closed without merging keeps its branch.

Before each push to the branch of an item this session took over or holds, read the item's `Now:` line. An item of this session's whose `Now:` line, at any read, names a takeover by another session later than this session's own start or take-over of it is no longer this session's: stop work on it, push nothing more to its branch, and tell the maintainer.

## Unfinished

A worktree is unfinished with uncommitted changes, unpushed commits, or an unfinished round. Never reset, stash, clean or force-remove it. When its round is finished and it is clean, go on with the step it waited for. While it waits on the maintainer, keep it. Otherwise continue the same implementer where the host still knows it; where not, commit its work as it stands (`git -C <path> add -A`, then `git -C <path> commit` with a subject saying an earlier implementer stopped), remove the worktree once `git -C <path> status --porcelain --ignored` prints nothing, and start a fresh implementer told what stopped. With ignored files left, keep and list the worktree until the maintainer says to drop them. A refused step keeps and lists the worktree.

## After merge

Where a background command's end wakes the session, the wait (`mentat:backlog` "Ending a session") is one background `mentat wait-merge` over its Ready, held and blocked pull requests not handed over, replacing any running one. Exit 0: each pull request it names counts as the maintainer's merge word (`../review/after-ready.md`), or, after a compaction or resume since the wait started, as a merge the recovery read found, as `SKILL.md` "Held items" limits. Exit 2: say in one line that merges go unnoticed until the maintainer says so, and start no new wait in that turn. Exit 3: run it again. Others: any step it names. A wake waits for a running implementer, review or test step and leaves an open question open.

When #N is found merged, run `mentat worktree cleanup <N> <branch>` for this session's branch only (a host making no worktree: `mentat-git cleanup <N> <branch> --agent <your name>`). Exit 0: done. Exit 1: keep what it names and list it for the maintainer. Exit 2 or 64: change nothing and say so. A branch whose pull request closed without merging is kept until the maintainer says to drop it.
