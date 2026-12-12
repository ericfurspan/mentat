# Architecture

## Parts

- `rules.md`: core rules, which `hooks/session-start` prints into sessions where Mentat is on.
- `skills/`: one skill per workflow step: `plan`, `backlog`, `build`, `pr` and `review`.
- `agents/`: the implementer (`builder.md`).
- `hooks/`: session-start and merge (`no-merge`) hooks. Session start also turns the git hooks on for agents' `git` through Claude Code's session env file (`hooks/lib/git-env.sh`).
- `git-hooks/`: git hooks for agents' `git`, on when `gitleaks` and `jq` are installed and no other hooks path is set ([setup](setup.md#git-hooks)).
- `bin/mentat` and `lib/`: the `mentat` command, which runs reviews and checks that always give the same answer.
- `plugins/`: optional modules: `mentat-reviewers`, `mentat-public-text`, `mentat-linear` and `mentat-lead` (the `lead` skill).

## The loop

You plan a change with Claude (`/mentat:plan`): an interview, a draft outside the repository, a second opinion from another model when you want one or a real doubt needs it, and your answer to each open point; on your final yes, `mentat spec check` checks the draft against the fingerprint you saw and the spec goes on the item in your tracker (a GitHub issue by default), which waits in Todo until you start it. A small change needs no spec, and its review says when it does. An implementation session gives each item an implementer in its own worktree, groups or splits items into pull requests as review needs, and runs reviews within a fixed 3-head budget. After green CI, each head needs one finished review by a fresh-context agent that did not implement its newest changes: `mentat review` runs Claude, and with `mentat-reviewers` on, `mentat review --outside` runs one listed, available outside reviewer per pull request, taking turns by pull request number, and every such reviewer when the change touches access, tokens and credentials or the sandbox, or with `--all`, each only where no `mentat build-record` record names it for the commits since the last head such a reviewer finished on; the session runs whichever is eligible (with outside reviewers off or none listed, Claude reviews its own changes, as a weaker review). Reviews do full-diff Discovery on Head 1, after a spec change or for a missed reviewer, and deterministic Scoped Verification on Heads 2 and 3. Non-blocking findings stay in comments and exit clean; blocking findings are batched into one fix push or answered. A ready pull request gets a "Ready to merge" line; you merge it.

## Code and prompts

Code enforces these, among others:

- `hooks/no-merge` denies `gh pr merge`, merges and auto-merge through `gh api`, and MCP merge tools, and denies when it cannot decide.
- The git hooks, where on, refuse a staged or pushed likely secret and a push updating a non-local remote's default branch.
- The `mentat-public-text` hook denies a listed `gh` or GitHub MCP write holding a private word or home path.
- `mentat review` enforces the 3-head review budget, waits for any CI on the head, then refuses when a `mentat build-record` record names Claude for the head's newest changes, before launching Claude headless in a temporary worktree with read tools only, enforces the blocking-only exit gate, and runs a publish check before posting.
- `mentat spec check` refuses a planning draft with an open marker, in a git work tree or changed since the maintainer's yes. `mentat fingerprint` and `mentat worktree` compute spec fingerprints, make and check branches, check worktrees and merge heads for the combined test; `mentat takeover` checks a handed-over branch against its hand-over record; `mentat build-record` records on a pull request which agents made its newest commits, which `mentat status` counts and the review commands read so that no agent reviews changes it made; `mentat check` reports the setup.
- `mentat-git`, which a sandboxed agent runs outside its sandbox, commits in an agent worktree, makes worktrees (a combined-test one with `mentat-git combine`), fetches, merges origin's default branch into an agent's branch from git objects alone with `mentat-git merge`, removes a worktree it made with `mentat-git remove`, cleans up after a merge with `mentat-git cleanup`, pushes an agent's branch at the head it expects with `mentat-git push`, and with `mentat-git pr` opens, edits, marks ready, closes, comments on and replies in review threads of its pull requests, never merging, starting with no environment and reading its lists from the account's own home. A commit takes two steps: inside its sandbox the agent runs `mentat-stage`, which stages every change on the worktree's `HEAD` with an index and objects of its own and writes the objects the repository lacks as a pack to the worktree's `.mentat-stage/stage.pack`, writing nothing in the git folder, and prints the arguments for the second step; then `mentat-git commit <worktree> --tree <id> --base <commit>` takes that pack as data, checks it as a git server checks a push and commits the tree, never reading the worktree's files. Unlike the hooks, it is a security boundary ([0018](adr/0018-mentat-git-is-a-boundary-a-sandbox-crosses.md), [0021](adr/0021-mentat-git-publish-crosses-the-same-boundary.md), [0022](adr/0022-mentat-git-commit-takes-a-staged-tree.md)).

Prompts carry the workflow: `rules.md`, skills and agent files tell agents when a plan comes first, what goes to you, how to sort findings and when a pull request is ready. [invariants.md](invariants.md) lists each guardrail and rule, the file holding it and how it is checked.

The hooks are nets for mistakes, not security boundaries: another command form can get past them.
