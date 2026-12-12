<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mentat-mark-dark.svg">
    <img src="docs/images/mentat-mark.svg" alt="Mentat" width="80" height="80">
  </picture>
</p>

<h1 align="center">Mentat</h1>

<p align="center"><a href="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml"><img src="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml/badge.svg" alt="tests"></a></p>

**Mentat is a Claude Code workflow plugin for planning changes with Claude, implementing them in worktrees, reviewing pull requests, and merging them yourself.**

![Mentat's workflow, described below.](docs/images/mentat-loop.svg#gh-light-mode-only)![Mentat's workflow, described below.](docs/images/mentat-loop-dark.svg#gh-dark-mode-only)

## Requirements

- macOS
- Claude Code 2.1.295 or later
- The GitHub CLI (`gh`), signed in
- `jq`, which macOS includes from macOS 15 (`brew install jq` on earlier versions)
- A GitHub repository you can push branches to and merge pull requests in; its GitHub issues hold the backlog unless AGENTS.md names an external one, such as Linear with `mentat-linear`

## Quick start

Inside the repository that will use Mentat, run:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope local
```

Then start Claude Code there and ask for a change.

`--scope local` installs Mentat for that repository only. For a project scope install, updates, or repositories that require approving reviews, see [Setup](docs/setup.md).

## How it works

**Plan.** Claude interviews you one question at a time and drafts a short spec outside the repository. When you ask, or a real doubt needs it, it gets a second opinion from the first listed outside reviewer, other than the model leading, that answers (`mentat-reviewers`). It asks you to confirm, change or drop each open point, then for one final yes. On your yes, Claude records it in your tracker, GitHub issue #42 by default, where it waits until you ask for it or type `/mentat:build`. A small change skips the spec; review still runs.

**Implement and review.** An implementer agent makes the change in its own git worktree, leaving the main checkout untouched. Claude opens pull request #43 (or splits the work into several, or groups small items into one, when that reviews better), and a fresh agent that did not implement its newest changes reviews it: Claude or an outside reviewer, whichever is eligible; with no outside reviewer on, a fresh Claude session reviews even changes Claude implemented, as a weaker review. The main session picks the findings worth fixing, an implementer fixes them, and the review runs again, until nothing blocking is left or three versions of the pull request have been reviewed.

**Ship.** When the pull request is ready, Claude reports `🔔 Ready to merge: #43 (#42)`. Merge it on GitHub, which closes issue #42. Mentat's rules forbid agents to merge. After the merge, tell Claude, or let its merge wait see it, and it deletes the branch and its clean worktree. Making each new item's branch also removes any session's merged, idle, clean worktrees in `.claude/worktrees/` and their branches; `mentat worktree sweep --list` says what stays and why.

## Optional modules

Install any of these with `claude plugin install <module>@mentat`:

- `mentat-reviewers`: the other models you list can review pull requests they did not implement, so the review stays independent when Claude implemented the change, and give planning's second opinion, from the first listed reviewer other than the leading model that answers. Needs [setup](docs/setup.md#outside-reviews).
- `mentat-lead`: "grill me" starts an interview on a plan, one decision at a time; `lead` hands a repository's agreed work from one agent to another, checked with `mentat takeover`.
- `mentat-linear`: keeps planned work in Linear instead of GitHub issues ([setup](docs/settings.md#agentsmd-lines)); `/mentat-linear:triage` walks through new ideas one at a time.
- `mentat-public-text`: blocks agent posts to GitHub that contain the home folder path or words marked private.

## Docs

[Setup](docs/setup.md) · [Settings](docs/settings.md) · [Architecture](docs/architecture.md)

## Credits

Skills' `CREDITS.md` files credit sources; some hold third-party licenses.
