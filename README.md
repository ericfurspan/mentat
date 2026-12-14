<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mentat-mark-dark.svg">
    <img src="docs/images/mentat-mark.svg" alt="Mentat" width="80" height="80">
  </picture>
</p>

<h1 align="center">Mentat</h1>

<p align="center"><a href="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml"><img src="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml/badge.svg" alt="tests"></a></p>

**Mentat is a Claude Code workflow plugin for planning changes with Claude, implementing them in worktrees, reviewing pull requests, and merging them yourself.**

![How Mentat works: 1, you approve the plan; 2, an agent builds it; 3, Claude reviews it in a fresh session, or outside reviewers you add review it; 4, you merge.](docs/images/how-it-works.svg#gh-light-mode-only)![How Mentat works: 1, you approve the plan; 2, an agent builds it; 3, Claude reviews it in a fresh session, or outside reviewers you add review it; 4, you merge.](docs/images/how-it-works-dark.svg#gh-dark-mode-only)

## Features

- **Spec first.** A change that needs a spec waits for your yes.
- **Isolated builds.** Each change gets its own git worktree.
- **Fresh-session review.** Claude reviews each PR in a fresh session that did not write it, recorded as same-model; with the optional `mentat-reviewers` module, outside reviewers you list review a PR Claude built instead, never one recorded as having built the change, recorded as independent.
- **Second opinions.** Another model can check a plan first.
- **You merge.** Agents open and fix PRs; a hook rejects their merge commands.
- **Secret scanning.** With `gitleaks` installed, hooks refuse commits holding a likely secret.
- **One way out.** Once [set up](docs/setup.md#sandboxed-agents), sandboxed agents write to git and GitHub only via `mentat-git`.
- **Your tracker.** GitHub issues, or Linear with a module. With GitHub issues, your own instructions can keep undecided ideas in another Inbox, so none is published ([settings](docs/settings.md#agentsmd-lines)).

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

Then start Claude Code there and ask for a change. A first run looks like this:

1. You ask: `Add a --json flag to the export command.`
2. Claude asks its plan questions one at a time, then shows a short spec. You answer them and say `yes`. The spec goes on an item in your tracker, say #42, and nothing is built yet.
3. You ask: `Implement #42.`
4. An implementer agent builds it in its own worktree, Claude opens the pull request, the review runs and blocking findings get fixed.
5. Claude reports `🔔 Ready to merge: #43 (#42)`, and you merge it on GitHub.

[#693](https://github.com/ericfurspan/mentat/pull/693) in this repository shows the result: its description, and its Mentat comment with the build records, the finished review and the Ready check. It used outside review, through `mentat-reviewers`.

`--scope local` installs Mentat for that repository only. For a project scope install, updates, or repositories that require approving reviews, see [Setup](docs/setup.md).

## How it works

**Plan.** Claude interviews you one question at a time and drafts a short spec outside the repository. When you ask, or a real doubt needs it, another model gives a second opinion. On your yes, the spec goes on an item in your tracker (GitHub issues by default) until you ask for it to be implemented. A small change skips the spec; review still runs.

**Implement and review.** An implementer agent makes the change in its own git worktree, leaving your checkout untouched, and Claude opens the pull request. By default Claude reviews it in a fresh session that never saw the build; the same model wrote it, so the Ready check records the review as same-model. With the optional `mentat-reviewers` module, the outside reviewers you list review a pull request Claude built instead of Claude, never one recorded as having built the change, and the Ready check records an independent review. Blocking findings get fixed and reviewed again, for up to three reviewed versions of the pull request.

**Ship.** When the pull request is ready, Claude reports `🔔 Ready to merge: #43 (#42)`. You merge it on GitHub; Claude then deletes the branch and its worktree.

## What code enforces

Prompts carry the workflow, but these rules hold in code:

- **No agent merges.** A hook denies merge commands, merge API calls and merge tools, and denies when it can't tell.
- **Secret scans and branch protection.** Once `gitleaks` is installed ([setup](docs/setup.md#git-hooks)), git hooks refuse agents' commits and pushes that hold a likely secret, and agents' pushes to a remote's default branch.
- **No outside self-review.** The review command refuses an outside reviewer that wrote the newest changes, and stops after three reviewed versions.
- **One gate out of the sandbox.** Once [set up](docs/setup.md#sandboxed-agents), a sandboxed agent commits, pushes and opens pull requests only through `mentat-git`, which never merges.

The hooks catch mistakes; `mentat-git` is the security boundary. [Architecture](docs/architecture.md#guardrails) lists each rule code enforces and the test that checks it.

## Optional modules

Install any of these with `claude plugin install <module>@mentat`:

- `mentat-reviewers`: other models you list review pull requests they didn't write and give planning's second opinion. Needs [setup](docs/setup.md#outside-reviews).
- `mentat-lead`: picks up agreed work another session left, after `mentat takeover` checks its branch against the hand-over record.
- `mentat-linear`: keeps planned work in Linear instead of GitHub issues ([setup](docs/settings.md#agentsmd-lines)).
- `mentat-public-text`: blocks raw `gh` writes, steering them to `mentat pr`, `issue` and `api`, which refuse text holding the home folder path or words marked private, and checks GitHub MCP writes the same way.

## Docs

[Setup](docs/setup.md) · [Settings](docs/settings.md) · [Outside reviewers](plugins/mentat-reviewers/README.md) · [Architecture](docs/architecture.md) · [Decision records](docs/adr/) · [Changelog](CHANGELOG.md)

## License

MIT. Skills' `CREDITS.md` files credit their sources; some hold third-party licenses.
