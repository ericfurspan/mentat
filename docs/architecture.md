# Architecture

## Parts

- `rules.md`: the core rules, which `hooks/session-start` prints into each session where Mentat is on.
- `skills/`: one skill per workflow step: `plan`, `backlog`, `build`, `pr` and `review`.
- `agents/builder.md`: the implementer.
- `hooks/`: the session-start, merge (`no-merge`) and no-skipped-hooks hooks. Session start also turns the git hooks on for agents' `git`.
- `git-hooks/`: git hooks for agents' `git`, on when `gitleaks` and `jq` are installed and no other hooks path is set ([setup](setup.md#git-hooks)).
- `bin/mentat` and `lib/`: the `mentat` command, which runs reviews and the checks that must always give the same answer.
- `bin/mentat-git`: the one way a sandboxed agent commits, pushes and writes pull requests.
- `plugins/`: the optional modules `mentat-reviewers`, `mentat-public-text`, `mentat-linear` and `mentat-lead`.

## The loop

You plan a change with Claude (`/mentat:plan`); on your final yes, `mentat spec check` checks the draft against the fingerprint you saw, and the spec waits on an item in your tracker until you start it. An implementation session gives each item an implementer in its own worktree and opens the pull request. After green CI, an agent that did not write the newest changes reviews each head: an outside reviewer from `mentat-reviewers`, or, with none listed, Claude in a fresh session as a weaker review. Blocking findings are fixed in one push or answered, within three reviewed heads; a ready pull request gets a "Ready to merge" line, and you merge it.

Prompts (`rules.md`, the skills and the agent file) carry the workflow; the table below is what code enforces. The hooks are nets for mistakes, not security boundaries: another command form can get past them. `mentat-git` runs outside an agent's sandbox, so it is a boundary: it starts with no environment, reads its settings from your account's own home, takes a commit as a staged tree it checks as a git server checks a push, and never merges ([0018](adr/0018-mentat-git-is-a-boundary-a-sandbox-crosses.md), [0022](adr/0022-mentat-git-commit-takes-a-staged-tree.md), [0044](adr/0044-mentat-git-replaces-mentat-publish.md)).

## GitHub backends

Every GitHub read and write Mentat makes, apart from `mentat check`'s `gh auth status` sign-in check, goes through `gh_call` in `lib/github.sh`, which takes `gh`'s own arguments. By default it runs `gh` with the session's sign-in. A sandboxed agent has no `gh` sign-in, and its tokens must never sit in an argument, a file or a log, so `mentat-git` switches `gh_call` to a second backend: Mentat's own `curl` requests with the Keychain tokens, which take only the `gh` forms Mentat uses and refuse any other, sending nothing ([0026](adr/0026-skills-and-commands-call-mentats-gh-shaped-transport.md)).

The token backend serves `mentat-git` alone: its own calls and the Mentat code it runs, which are `ci`, `build-record`, `wait-merge`, `status`, `ready` and `review`, the pull request reads and writes (`pr view`, `pr diff`, `pr create`, `pr edit`, `pr ready`, `pr close`, `pr comment` and `pr reply`) and issue reads (`issue view`). A skill's step reaches it only through the `mentat-git` form the skill names for a host making no worktree, which need not be the same command: the Ready gate's `mentat pr ready <N>` and `mentat pr edit <N> --add-reviewer <owner>` are one `mentat-git pr ready <N> --agent <your name>` there, as `mentat-git pr edit` takes no `--add-reviewer`. Everything else uses the host's `gh`: every `mentat` command a skill runs, so `mentat issue` writes and `mentat api` always do, as `mentat-git` has no form for them; `mentat check`'s account reads; and `mentat worktree cleanup`.

`tests/github.sh` keeps the two in step: it runs each `mentat pr`, `mentat issue` and `mentat api` command the rules, agents and skills name, inline or in a fenced example, and each transport call in the code `mentat-git` runs, through the token backend offline, and fails on any form it refuses or any call it has no fixture for. It checks that the token transport takes each form, not that `mentat-git` has a command for it; a sandboxed host uses the `mentat-git` forms the skills name for a host making no worktree. `mentat-git pr edit`, whose arguments are built in shell, runs through its own code there.

## Guardrails

| Rule | Enforced by | Tested by |
|---|---|---|
| No agent merges or turns on auto-merge. | `hooks/no-merge`, which also denies when it cannot decide; `mentat-git pr` has no merge | `tests/no-merge.sh`, `tests/mentat-git-publish.sh` |
| Agents' git hooks are not skipped. | `hooks/no-skipped-hooks` | `tests/no-skipped-hooks.sh` |
| No likely secret is committed or pushed, and no agent push updates a remote's default branch. | `git-hooks/` | `tests/git-hooks.sh`, `tests/mentat-git.sh` |
| A sandboxed agent writes to git and GitHub only through `mentat-git`, in its own worktree, on a repository its token can push to. | `bin/mentat-git`, `lib/mentat-git.sh`, `lib/mentat-git/`, `bin/mentat-stage` | `tests/mentat-git.sh`, `tests/mentat-git-publish.sh`, `tests/mentat-stage.sh` |
| Public text holds no private word or home path. | `mentat pr`, `issue` and `api` writes (`lib/github.sh`), the `mentat-public-text` hook, which denies raw `gh` writes and checks GitHub MCP writes, `lib/publish-check.sh`, `mentat-git push` and `pr` | `tests/github.sh`, `tests/public-text.sh`, `tests/publish-check.sh`, `tests/private-match.sh` |
| By default Claude reviews in a fresh session that did not write the change, recorded as same-model when Claude built it; an outside reviewer never reviews a round a build record names it for. | `mentat build-record`, read by `mentat review` | `tests/build-record.sh`, `tests/review-local.sh`, `tests/review-outside.sh` |
| A failed, timed-out, empty or INCOMPLETE review is not a pass; only blocking findings call for a fix push; review stops after three heads. | `lib/review.sh`, `lib/shared.sh`, `lib/shared/review.sh` | `tests/review-local.sh`, `tests/review-outside.sh`, `tests/status.sh` |
| A pull request goes Ready only on an unmoved head with an eligible finished review, CI passed or none, an owner review not missing, the `## Decisions and Risks` section and no merge conflict or required update GitHub reports, each Ready check recorded in its Mentat comment. | `mentat ready` (`lib/ready.sh`), `mentat-git ready` | `tests/ready.sh`, `tests/mentat-git-publish.sh` |
| A head not covered by the current spec's fingerprint needs another review. | `lib/review.sh`, `lib/status.sh` | `tests/fingerprint.sh`, `tests/status.sh` |
| A planning draft with an open marker, in a git work tree or changed since your yes is refused, and one for a public repository holding a private word or home path is refused before your yes. | `mentat spec check` (`lib/spec.sh`) | `tests/spec.sh` |
| A local backlog item is written only by `mentat item`, outside any git work tree, one write at a time per repository and never over a newer one; its spec is agreed in one write; a pull request carrying a `Local spec` line is reviewed and Ready only against the approved spec of the one item linking it. | `mentat item` (`lib/item.sh`), `lib/review.sh`, `lib/ready.sh` | `tests/item.sh`, `tests/ready.sh`, `tests/review-local.sh` |
| An implementer leaves the main checkout untouched, and a run's pull requests pass tested together. | `mentat worktree` (`lib/worktree.sh`) | `tests/worktree-check.sh`, `tests/worktree-merge.sh` |
| The pull request description keeps the `## Decisions and Risks` heading `mentat status` reads. | `lib/status.sh` | `tests/status.sh`, `tests/run` |
| The rules' approval and never-do sections, which no `AGENTS.md` loosens, stay word for word. | `rules.md` | `tests/run`, against `tests/fixtures/rules-safety.md` |
| CI declares its permissions and pins its actions. | `.github/workflows/tests.yml` | `tests/run` |
