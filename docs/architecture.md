# Architecture

## Parts

- `rules.md`: core rules, which `hooks/session-start` prints into sessions where Mentat is on.
- `skills/`: one skill per workflow step: `plan`, `backlog`, `build`, `pr` and `review`.
- `agents/`: implementer (`builder.md`) and plan checker (`plan-checker.md`), which checks a plan and its drafted agreement question before agreement and, in its proposal check, one recommendation before a reversal or a lead's take-over question.
- `hooks/`: session-start and merge (`no-merge`) hooks. Session start also turns the git hooks on for agents' `git` through Claude Code's session env file (`hooks/lib/git-env.sh`).
- `git-hooks/`: git hooks for agents' `git`, on when `gitleaks` and `jq` are installed and no other hooks path is set ([setup](setup.md#git-hooks)).
- `bin/mentat` and `lib/`: the `mentat` command, which runs reviews and checks that always give the same answer.
- `plugins/`: optional modules: `mentat-reviewers`, `mentat-public-text`, `mentat-linear` and `mentat-lead` (the `grill` and `lead` skills).

## The loop

You plan a change with Claude (`/mentat:plan`). A fresh agent checks the plan, unless the request is small and clear, and you agree once; the spec goes on the item. An implementation session gives each item an implementer in its own worktree, opens one pull request per item and, except where an agreed [fast track](../skills/review/SKILL.md#fast-track)'s diff qualifies, runs reviews within a fixed 3-head budget, by fresh-context agents that did not implement the newest changes: after green CI, `mentat review` runs Claude and, with `mentat-reviewers` on in [committed settings](settings.md), `mentat review --outside` runs every listed, available outside reviewer in parallel on the same head, each only where no `mentat build-record` record names it for the commits since the last head such a reviewer finished on (with none listed, Claude reviews its own changes too) (full-diff Discovery on Head 1, after a spec change or for a missed reviewer, and deterministic Scoped Verification on Heads 2 and 3). Non-blocking findings stay in comments and exit clean; blocking findings from both are batched into one fix push or answered. A ready pull request gets a "Ready to merge" line; you merge it.

## Code and prompts

Code enforces these, among others:

- `hooks/no-merge` denies `gh pr merge`, merges and auto-merge through `gh api`, and MCP merge tools, and denies when it cannot decide.
- `hooks/plan-check-limit` allows the plan checker one plan check per item in a session, with one retry after a reply with no verdict line.
- The git hooks, where on, refuse a staged or pushed likely secret and a push updating a non-local remote's default branch.
- The `mentat-public-text` hook denies a listed `gh` or GitHub MCP write holding a private word or home path.
- `mentat review` enforces the 3-head review budget, waits for any CI on the head, then refuses when a `mentat build-record` record names Claude for the head's newest changes, before launching Claude headless in a temporary worktree with read tools only, enforces the blocking-only exit gate, and runs a publish check before posting.
- `mentat fingerprint` and `mentat worktree` compute spec fingerprints, make and check branches, check worktrees and merge heads for the combined test; `mentat takeover` checks a handed-over branch against its hand-over record; `mentat build-record` records on a pull request which agents made its newest commits, which `mentat status` counts and the review commands read so that no agent reviews changes it made; `mentat publish` handles allowlisted pushes, pull request creation and edits, ready-for-review transitions and comments under a dedicated Keychain token with the strict public-text matcher and refusal of review and record headings; `mentat check` reports the setup.
- `mentat-git`, which a sandboxed agent runs outside its sandbox, commits in an agent worktree, makes worktrees (a combined-test one with `mentat-git combine`), fetches, merges origin's default branch into an agent's branch from git objects alone with `mentat-git merge`, removes a worktree it made with `mentat-git remove`, cleans up after a merge with `mentat-git cleanup`, pushes an agent's branch at the head it expects with `mentat-git push`, and with `mentat-git pr` opens, edits, marks ready, closes, comments on and replies in review threads of its pull requests, never merging, starting with no environment and reading its lists from the account's own home. A commit takes two steps: inside its sandbox the agent runs `mentat-stage`, which stages every change on the worktree's `HEAD` with an index and objects of its own and writes the objects the repository lacks as a pack to the worktree's `.mentat-stage/stage.pack`, writing nothing in the git folder, and prints the arguments for the second step; then `mentat-git commit <worktree> --tree <id> --base <commit>` takes that pack as data, checks it as a git server checks a push and commits the tree, never reading the worktree's files. Unlike the hooks, it is a security boundary ([0018](adr/0018-mentat-git-is-a-boundary-a-sandbox-crosses.md), [0021](adr/0021-mentat-git-publish-crosses-the-same-boundary.md), [0022](adr/0022-mentat-git-commit-takes-a-staged-tree.md)).

Prompts carry the workflow: `rules.md`, skills and agent files tell agents when a plan comes first, what goes to you, how to sort findings and when a pull request is ready. [invariants.md](invariants.md) lists each guardrail and rule, the file holding it and how it is checked.

The hooks are nets for mistakes, not security boundaries: another command form can get past them.

## Prompt size

Measured 2026-11-27: the words in Mentat's prompt files before the 1.0 rewrite and at this page's base. The files: `rules.md`, every `.md` file under `agents/`, `skills/` and `plugins/*/skills/`, except `CREDITS.md`. Run from a clone's root, for each commit:

```bash
git grep -h -I -e '' <commit> -- rules.md 'agents/*.md' 'skills/*.md' 'plugins/*/skills/*.md' ':(exclude)*CREDITS.md' | wc -w
```

| Commit | What it includes | Files | Words |
| --- | --- | --- | --- |
| `bada73e` | No rewrite stage: the last merge before #531 (#530). | 36 | 40014 |
| `6608a62` | All eight rewrite stages: #531 fingerprint and worktree checks into the `mentat` command; #533 the orchestrator's state store into it; #532 behavior evals; #534 the invariant checklist; #536 outside reviewers behind one adapter, review skill short; #546 `/mentat:plan` and `rules.md` short; #538 implement, backlog, pr and agent prompts short; #540 the orchestrator and Linear modules. Also the other merges from #531 on (#535, #539, #542, #543, #545 and #547 to #553). | 22 | 28235 |

The 22 files at `6608a62`, in shell brace form:

```text
rules.md agents/{builder,plan-checker}.md
skills/backlog/{SKILL,github,records}.md skills/build/{SKILL,helpers,redirect}.md
skills/plan/{SKILL,session}.md skills/pr/SKILL.md
skills/review/{SKILL,after-ready,findings,ready-gate,stop}.md
plugins/mentat-lead/skills/{grill/SKILL,orchestrate/SKILL,orchestrate/build-sessions}.md
plugins/mentat-linear/skills/{linear,triage}/SKILL.md
```

`bada73e` has these except `skills/plan/`'s two, plus four in the planning skill's older folder, another backlog file and these 11:

```text
plugins/mentat-lead/skills/retro/SKILL.md
skills/{backlog/{agent-records,assumptions,filing,item-reads,replies,spec-fixes,start-waits,waits},review/{fast-track,review-depth}}.md
```

Replace `-h` with `-l` and drop the final `wc` to list a commit's files.

Part of the drop is text moved into the `mentat` command ([decision record 0005](adr/0005-deterministic-checks-live-in-the-mentat-command.md)), and not all of it comes from the rewrite stages.

These counts measure text size, not behavior. They are not the session-start budget `tests/run` checks (`word_budget`), which counts what loads with every module on: `rules.md` and the skill and agent descriptions that load.
