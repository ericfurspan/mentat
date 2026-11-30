<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mentat-mark-dark.svg">
    <img src="docs/images/mentat-mark.svg" alt="Mentat" width="80" height="80">
  </picture>
</p>

<h1 align="center">Mentat</h1>

<p align="center"><a href="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml"><img src="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml/badge.svg" alt="tests"></a></p>

**Mentat is a Claude Code plugin. You agree on a spec with Claude. One agent builds the change, another reviews the pull request, and only you merge.**

![Mentat's workflow in two lanes, you and agents: you and an agent plan together; a fresh agent checks most plans; you approve the spec; an agent implements it in a worktree; a separate agent reviews the pull request, sending fixes back; you merge it.](docs/images/mentat-loop.svg#gh-light-mode-only)![Mentat's workflow in two lanes, you and agents: you and an agent plan together; a fresh agent checks most plans; you approve the spec; an agent implements it in a worktree; a separate agent reviews the pull request, sending fixes back; you merge it.](docs/images/mentat-loop-dark.svg#gh-dark-mode-only)

## How it works

- **Plan together.** You shape the change with Claude; a fresh agent checks most plans before you agree.
- **Build in isolation.** Each agreed item gets its own implementer, worktree and pull request.
- **Review with fresh eyes.** A new Claude reviews each push, within a round limit. A diff that cannot change code behavior or agents' instructions can skip review on a [fast track](skills/review/SKILL.md#fast-track), if you agree.
- **You merge.** A hook blocks agents' merges. [Opt-in](docs/setup.md#git-hooks) git hooks refuse agents' likely secrets and non-local pushes to the default branch.

[Architecture](docs/architecture.md).

## Optional modules

Each installs as `<module>@mentat`:

- `mentat-reviewers`: when configured, Codex reviews once Claude's review leaves nothing to push, and can give second opinions on plans.
- `mentat-lead`: the grill, an interview on your open decisions.
- `mentat-linear`: Linear as the backlog, and Inbox triage for any backlog ([`/mentat-linear:triage`](docs/settings.md#module-commands)).
- `mentat-public-text`: blocks supported GitHub writes, such as pull requests and comments, that hold home paths or private words you list.

## Requirements

- macOS, Claude Code 2.1.295 or later, `git`, `jq`, and `gh` signed in.
- For `mentat-reviewers`: each listed reviewer's command, signed in: Codex CLI, [outside the home folder](docs/setup.md#codex-outside-the-home-folder).
- For the git hooks: `gitleaks` ([setup](docs/setup.md#git-hooks)).

## Quick start

Install in a repository:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope project
```

This writes `.claude/settings.json`, turning Mentat on for everyone there (`--scope local`: only you; `--scope user`: every folder).

Then ask for a change in chat. When you agree on the spec, Mentat moves the item to Todo. You can [build it now or later](skills/plan/SKILL.md#starting-implementation). Filed ideas wait in Inbox or Backlog.

- `/mentat:plan [item id]`: plan an item together.
- `/mentat:build [item id ...]`: build agreed items.

Where pull requests need approval, give the agent a separate GitHub account.

- Update: `claude plugin marketplace update mentat`, then `claude plugin update mentat@mentat --scope <install-scope>` (re-copy any [git hooks](docs/setup.md#git-hooks)).
- Remove: `claude plugin uninstall mentat@mentat --scope <install-scope>`.

[`rules.md`](rules.md) holds core rules, `skills/` step details.

## Configuration

[docs/settings.md](docs/settings.md) lists [the AGENTS.md lines Mentat reads](docs/settings.md#agentsmd-lines), every setting, review tools included, and [breaking changes](docs/settings.md#breaking-changes).

## Credits

Skills' `CREDITS.md` files credit sources; some hold third-party licenses.
