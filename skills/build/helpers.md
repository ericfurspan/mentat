# Implementers

## Briefs

The implementer is the plugin's `agents/builder.md` (in Claude Code, `mentat:builder`; on a host loading no agent files, a fresh agent with its body and tools). Right before each call, run `printenv MENTAT_BUILDER_MODEL` (never the whole environment) and pass its value as the call's model, none when it is empty.

A brief names the branch, the session's own checkout and the main checkout, the AGENTS.md files that apply, what to change and what to leave alone, how the result will be checked, the test command, and any existing design the change must keep. For an item, it carries the current assumptions list from its agent records (`../backlog/records.md` "Assumptions"). An item's first brief names the unmerged earlier queued items and tells the implementer to stop and report before committing if its work needs one (`batch.md` "Needs an earlier item").

Fix a problem at the cause the evidence supports, checking related cases in proportion; with the cause unknown, find it first. Follow a correction within the agreed scope at once. Settle an outcome the spec leaves open and log it as `SKILL.md` step 4 says; a change of scope, or a decision the spec or the maintainer reserved, goes to them as one question before that part is implemented.

## Other files

Read `batch.md` when the run has more than one item, a held item, a blocked pull request, or two or more Ready-candidate heads (one item over several pull requests included). Read `recovery.md` after a compaction or resume, on a takeover (with or without a hand-over record), and when an implementer stops with no worktree.

## Worktree

Make the item's branch with `mentat worktree branch <branch>` (exits: `SKILL.md` step 5); it carries the item id as the adapter says, and none for a local backlog item, whose branch and pull requests are recorded on the item instead (`mentat:backlog`'s `local.md`). Each implementer runs in a worktree the host makes and reports its absolute path, `<path>` below; a host making no worktree uses the path `mentat-git worktree` prints, with `--resume` for a branch this session holds.

The main session never changes directory into a worktree; it uses `git -C <path>`. Once the round is finished and `git -C <path> status --porcelain` prints nothing, take `<head>` from `git -C <path> rev-parse HEAD`, test it ("Testing"), and push it with `git -C <path> push origin <head>:refs/heads/<branch>` (a host making no worktree: `mentat-git push <path> --agent <your name> --head <head>`). Then remove the worktree with `git worktree remove <path>` (a host making no worktree: `mentat-git remove <path> --agent <your name>`), never `--force`; a refused removal keeps it, listed as unfinished.

Before a head is reviewed, `mentat build-record <N> --head <head> [--model <id>] [--effort <level>] <name>...` records who made its new commits, with the implementer's model and effort when known (`mentat:review` step 1): `claude` or the implementing model's reviewer name for implementer rounds, an outside agent's own name for its commits, and `maintainer` for commits on a head this session did not push, unless a hand-over record names their maker. A `claude` round always passes `--model`: `MENTAT_BUILDER_MODEL`, else the session's own model, since a fallback review never counts on a round whose `claude` record gives none. For a head this session did not push, `<head>` is the full id `mentat pr view <N> --json headRefOid` gives.

## One implementer per branch

Each round is a fresh implementer, started in the background. The main checkout is the parent of `git rev-parse --path-format=absolute --git-common-dir`. When an implementer ends, run the main-checkout check.

A round is finished only when its report says the work is done and committed. A report that it needs an earlier item's change goes as `batch.md` "Needs an earlier item" says. Any other report, or none, leaves the round unfinished: nothing of it is tested, pushed or reviewed, and it goes on as "Unfinished" says (with no worktree, as `recovery.md` says). Only a stop the session cannot resolve, such as one needing a change of scope, goes to the maintainer.

## Main-checkout check

Before each brief, run `mentat worktree snapshot` for the main checkout, and `mentat worktree snapshot <checkout>` for the session's own when it differs, keeping each line. Exit 2 or 64: start no implementer and tell the maintainer what it printed. After the implementer reports, run `mentat worktree verify "<line>" [<checkout>]` with each line. Exit 0: unchanged; when it says the snapshot's checkout was not clean, the final message calls the check weaker. Exit 1, 2 or 64: start no further implementer, change nothing in either checkout, and tell the maintainer the paths and what it printed.

## Testing

Before pushing, test the commit with a clean working tree yourself, not trusting the implementer's report, unless the repository's AGENTS.md says CI runs the test command on every pull request. Then CI is that run, except that after CI fails on the branch the next commit is tested before it is pushed, and a head with no CI runs is tested before any review of it counts. Test in a worktree outside every checkout: `git worktree add --detach <temporary path> <commit>`, the test command there with its output saved outside it, then `git worktree remove <temporary path>`.

## Before Ready lines

In the session that ran the run, right before a message that would give Ready lines, count the candidates (heads `../review/ready-gate.md` marked eligible) together with the run's other open Ready pull requests. Two or more: run `batch.md` "Combined test". With fewer, nothing extra runs, and the candidate passes once `mentat pr view <N> --json state,headRefOid` finds its pull request open at that same head; a candidate whose head moved goes back to `mentat:review`, and a pull request no longer open leaves. Then run `../review/ready-gate.md` step 2 on the passing head before writing its Status line, merge wait or Ready line.

## Before each push

Before each push to the branch of an item this session took over or holds, read the item's `Now:` line. An item of this session's whose `Now:` line, at any read, names a takeover by another session later than this session's own start or take-over of it is no longer this session's: stop work on it, push nothing more to its branch, and tell the maintainer.

## Unfinished

A worktree is unfinished with uncommitted changes, unpushed commits, or an unfinished round. Never reset, stash, clean or force-remove it. When its round is finished and it is clean, go on with the step it waited for. While it waits on the maintainer, keep it. Otherwise continue the same implementer where the host still knows it; where not, commit its work as it stands (`git -C <path> add -A`, then `git -C <path> commit` with a subject saying an earlier implementer stopped), remove the worktree once `git -C <path> status --porcelain --ignored` prints nothing, and start a fresh implementer told what stopped. With ignored files left, keep and list the worktree until the maintainer says to drop them. A refused step keeps and lists the worktree.

## After merge

Where a background command's end wakes the session, the wait (`mentat:backlog` "Ending a session") is one background `mentat wait-merge` over its Ready, held and blocked pull requests not handed over, replacing any running one. Exit 0: each pull request it names counts as the maintainer's merge word (`../review/after-ready.md`), or, after a compaction or resume since the wait started, as a merge the recovery read found, as `batch.md` "Held items" limits. Exit 2: say in one line that merges go unnoticed until the maintainer says so, and start no new wait in that turn. Exit 3: run it again. Others: any step it names. A wake leaves an open question open.

When #N is found merged or closed and its item is in the local backlog, run `mentat item sync` (`mentat:backlog`'s `local.md`). When #N is found merged, run `mentat worktree cleanup <N> <branch>` for this session's branch only (a host making no worktree: `mentat-git cleanup <N> <branch> --agent <your name>`). Exit 0: done. Exit 1: keep what it names and list it for the maintainer. Exit 2 or 64: change nothing and say so. A branch whose pull request closed without merging is kept until the maintainer says to drop it.
