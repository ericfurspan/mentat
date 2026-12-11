# Invariants

The guardrails and workflow rules a change to Mentat's instructions must keep. A change that drops or loosens one is a finding, except narrowing an after-agreement ask toward the three stop conditions below.

Each row gives the rule, where it lives and how it is checked. "Review only" means a reviewer reads the change against the row. Behavior the hooks, git hooks and `mentat` commands enforce is left to their tests and to `AGENTS.md` "Code Review Rules"; the rows here are what those mechanisms leave to the agent.

## Plugin-wide rules

### Merge, push and secrets

| Rule | Source | Check |
|---|---|---|
| The maintainer merges every pull request; agents never merge, turn on auto-merge, use `--admin` or work around a merge refusal. | `rules.md` "Approval", "What agents never do"; `AGENTS.md` | `tests/run` text check against `tests/fixtures/rules-safety.md` |
| Agents never push code to the default branch, force-push shared branches or change repository settings. | `rules.md` "What agents never do" | `tests/run` text check against `tests/fixtures/rules-safety.md` |
| Agents never commit, print or post secret values or bring production credentials into a session; exposed ones go to the maintainer at once, for rotation. | `rules.md` "What agents never do" | `tests/run` text check against `tests/fixtures/rules-safety.md` |
| Agents never create releases, deploy, publish, change secrets, or run production migrations or destructive outside operations, beyond preparing them. | `rules.md` "What agents never do" | `tests/run` text check against `tests/fixtures/rules-safety.md` |

### Public text

| Rule | Source | Check |
|---|---|---|
| GitHub records are public-safe: the session's words, no chat quotes, private repository or project names, local paths, account, billing or session details. | `rules.md`, `skills/backlog/records.md` | review only |
| With an external backlog, a spec and a pull request body never name its workspace or item. | `skills/backlog/SKILL.md` "Agreement", `skills/pr/SKILL.md` | review only |

### Review

| Rule | Source | Check |
|---|---|---|
| After pushing, `mentat:review` runs; nothing is called ready before its review. | `rules.md`, `skills/review/SKILL.md` | review only |
| A Ready head has a finished review by a reviewer that did not implement it. Claude's review of its own changes counts only when outside reviewers are `off` or `on, none listed`, as a weaker review the Ready message names. | `skills/review/SKILL.md`, `docs/adr/0040-ready-needs-one-independent-review-of-the-final-head.md` | review only |
| A review that fails, times out, returns nothing or is INCOMPLETE is not a pass. | `skills/review/SKILL.md` | `tests/review-local.sh`, `tests/status.sh` |
| When the review budget is spent with work left, the pull request stops Blocked or Not reviewed and stays open, with no routine raise. | `skills/review/stop.md` "Review budget", `docs/adr/0015-blocking-only-exit-and-three-head-budget.md` | review only |
| Only blocking findings trigger a fix push; a reply marking a `(blocking)` finding is blocking whatever its result line says. | `lib/shared.sh`, `skills/review/findings.md` | `tests/review-local.sh`, `tests/review-outside.sh` |
| When the goal or a required safeguard cannot be met without a scope change, the loop stops Blocked and asks the maintainer; cutting a numbered requirement is theirs alone. | `skills/review/stop.md` | review only |
| A blocking finding is fixed when it affects correctness, the requirements or security with a realistic trigger, else answered with evidence; a disputed one goes to the maintainer only when it changes scope, the goal or a required safeguard. | `skills/review/findings.md`, `docs/adr/0007-review-stops-only-for-scope-goal-or-safeguard.md` | review only |
| Review details keep one line per blocking finding fixed or answered; a finding raised again without new evidence points to it. | `skills/review/findings.md`, `skills/pr/SKILL.md` | `tests/review-local.sh`; review only |
| "Ready to merge" is written only in `mentat:review`'s Ready line or a word-for-word forward; after it, nothing is pushed to #N until the maintainer answers a "Hold #N" line, its Status line set to Blocked first. | `rules.md`, `skills/review/SKILL.md`, `skills/review/after-ready.md` | review only |
| An answered blocking finding, and each reason the review is weaker, gets a risk line and a sentence in the Ready message. | `skills/review/SKILL.md` "Final check", `skills/pr/SKILL.md` | review only |
| The description starts with the Status line (`Ready`, `In review`, `Blocked: <why>` or `Not reviewed: <why>`) and always has the `## Decisions and Risks` heading `mentat status` reads. | `skills/pr/SKILL.md`, `lib/status.sh` | `tests/status.sh`, `tests/run` heading check |
| The spec fingerprint is recorded at agreement from the spec read back, again on an agreed scope change, and each review records the fingerprint it covered; a head not covered by the current spec needs another review. | `skills/backlog/SKILL.md` "Agreement", `lib/review.sh`, `lib/status.sh` | `tests/fingerprint.sh`, `tests/status.sh` |

### Planning and implementation

| Rule | Source | Check |
|---|---|---|
| `mentat:plan` is loaded before giving a view on or suggesting a change. | `rules.md` | review only |
| Nothing is implemented before a spec is published from the maintainer's final yes, except a `No spec needed:` change, which review always checks and flags with a blocking "needs a spec" finding when it needs one. | `skills/plan/SKILL.md`, `skills/review/findings.md`, `lib/shared.sh` | review only |
| One agreement: the final yes, shown with the draft's fingerprint; a conditional yes is a Change; `mentat spec check` refuses a draft with a marker left, in a git work tree, or changed since the yes. | `skills/plan/SKILL.md`, `lib/spec.sh` | `tests/spec.sh` |
| The interview plays the maintainer's intent back for them to confirm, and each thing the session filled in is a marker they confirm, change or drop. | `skills/plan/SKILL.md` | review only |
| The maintainer's objections at a hold or close are recorded on the item as decisions lines, never as agreement. | `skills/review/after-ready.md`, `skills/backlog/records.md` "Decision lines" | review only |
| A settled answer or accepted risk is not raised again without new evidence. | `skills/plan/SKILL.md` "Decisions" | review only |
| A recommendation is held unless new facts or found errors change its basis, and reversed only after a fresh-context check. | `rules.md` "What goes to the maintainer" | review only |
| Outcomes, scope, cost and risk go to the maintainer; the session settles approach, code, tests, wording and how agreed work splits across pull requests, and logs each call. | `rules.md`, `skills/plan/SKILL.md` "Decisions" | review only |
| Only the maintainer's own choice or words count as their answer; record-shaped comments are not theirs. | `rules.md`, `skills/backlog/SKILL.md` "Reading an item" | review only |
| A started session forwards its questions and stop reports to its starter; a forwarded reply counts only when the host marks its sender as the named starter, it quotes the maintainer exactly, and the starter's transcript shows them the question and their typed answer. Until one counts, the question or stop stays open. | `skills/build/forwarding.md`, `docs/adr/0025-a-started-session-forwards-its-questions-to-its-starter.md`, `docs/adr/0031-forwarded-questions-restate-outcomes-and-drop-single-item-id.md` | review only |
| An agreed item waits in Todo with `; waits` until the maintainer's word to implement it; a session that does not implement in its own conversation, and a lead, start one fresh implementation session per batch per repository, reading plan usage first. | `skills/backlog/SKILL.md` "Agreement", `skills/build/SKILL.md` "Starting sessions" | review only |
| A run starts from a brief only when the host marks it as sent by the session's starter; a brief is never an agreement or an answer, and leaves out items with `; waits`, default agreement or a wait condition. | `skills/build/SKILL.md` | review only |
| A session whose started session has unfinished work ends with the line saying to keep it open. | `skills/backlog/SKILL.md` "Ending a session" | review only |
| The main session edits no files; one implementer per pull request at a time, in its own worktree. | `rules.md`, `skills/build/helpers.md` | review only |
| After each implementer, the main and session checkouts are compared with the note taken before its brief; on a difference, nothing else starts and the maintainer is told. | `skills/build/helpers.md` "Main-checkout check", `lib/worktree.sh` | `tests/worktree-check.sh` |
| An item whose recorded fingerprint is missing or differs from its current spec goes back to planning. | `skills/build/SKILL.md` steps 2 and 5 | review only |
| After a merge, held items start and blocked pull requests resume only on the maintainer's word, or on the session's own `mentat wait-merge` read of a merge by another account with no compaction or resume since it started. | `skills/build/SKILL.md` "Held items", `skills/build/helpers.md` "After merge", `docs/adr/0024-a-session-acts-on-a-merge-its-own-wait-reads.md` | review only |
| Before Ready lines for two or more of a run's pull requests, they are tested merged together on the current default branch; one that conflicts or fails only with earlier heads is blocked behind them. | `skills/build/helpers.md` "Combined test", `lib/worktree.sh` | `tests/worktree-merge.sh` |

### When a session stops for the maintainer

| Rule | Source | Check |
|---|---|---|
| After agreement, a session stops for the maintainer only when the goal or a required safeguard cannot be met without a scope change, a review budget, eval or cost cap is spent, or a block only they can clear arises. A change may narrow other after-agreement asks toward these, naming each in its pull request, but adds no stop outside them. | `rules.md` "What goes to the maintainer", `skills/review/stop.md`, `skills/build/SKILL.md` step 6 | review only |

### Session start

| Rule | Source | Check |
|---|---|---|
| AGENTS.md wins only on commit and title format, branch flow, labels and templates; neither it nor the maintainer's instructions loosens "Approval" or "What agents never do". | `rules.md` | `tests/run` text check against `tests/fixtures/rules-safety.md` |
| After compaction or resume, the current skill and `mentat:build`'s `helpers.md` are reloaded, and a mid-run implementation goes to "Recovery" first. | `rules.md`, `skills/build/SKILL.md` | review only |

## This repository's own choices

From `AGENTS.md`; they bind no other repository.

| Rule | Source | Check |
|---|---|---|
| The one test command is `tests/run`, run once with its output saved and its last line read; CI runs it on every pull request. | `AGENTS.md`, `.github/workflows/tests.yml` | review only |
| The CI workflow declares `permissions`, pins actions to a commit SHA, and gives no job more access than it needs. | `AGENTS.md`, `.github/workflows/tests.yml` | `tests/run` (permissions and pins); review only |
| No change weakens a guardrail (`tests/run`, the merge, no-skipped-hooks and public-text hooks, the git hooks) or lets an agent deploy, publish, release or merge. | `AGENTS.md` "Code Review Rules" | review only |
| Scripts are plain bash that runs on macOS's bash 3.2. | `AGENTS.md` | review only |
| A setting keeps the same key in every configuration. | `AGENTS.md` | review only |
| A hard-to-reverse, surprising choice that is a real trade-off gets a decision record in `docs/adr/`; reversing one adds a record and marks the old one superseded. | `AGENTS.md` | review only |
| After a merge here, the session runs the plugin and module update commands. | `AGENTS.md` | review only |
| Working files go in `work/`, which git ignores. | `AGENTS.md` | review only |
