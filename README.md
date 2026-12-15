<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/mentat-mark-dark.svg">
    <img src="docs/images/mentat-mark.svg" alt="Mentat" width="80" height="80">
  </picture>
</p>

<h1 align="center">Mentat</h1>

<p align="center"><a href="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml"><img src="https://github.com/ericfurspan/mentat/actions/workflows/tests.yml/badge.svg" alt="tests"></a></p>

Mentat is a Claude Code plugin that takes a change from idea to a reviewed pull request that you merge.

## Features

- **Isolated builds.** Each pull request is built in its own git worktree; your checkout stays untouched.
- **Fresh-session review.** A session that didn't write the change reviews it, and blocking findings are resolved before it is Ready. The optional `mentat-reviewers` module adds outside reviewers.
- **You merge.** Agents open and fix pull requests; a hook denies their merge commands.
- **Plans when they matter.** Claude asks one question at a time and drafts a short spec for your yes; small changes skip it.
- **Secret scanning.** With `gitleaks` installed, git hooks scan agents' commits and pushes for likely secrets ([setup](docs/setup.md#git-hooks)).
- **Sandbox gate.** Once [set up](docs/setup.md#sandboxed-agents), sandboxed agents write to git and GitHub only through `mentat-git`.
- **Your tracker.** GitHub issues, Linear with `mentat-linear`, or a local backlog on your computer that keeps planning off GitHub (`MENTAT_LOCAL_BACKLOG` in [settings](docs/settings.md)). With GitHub issues, your own instructions can name a backlog home that holds every item until you agree its spec, so an issue opens only at agreement ([settings](docs/settings.md)).

[Architecture](docs/architecture.md#guardrails) lists each rule code enforces and the test that checks it.

## Requirements

- macOS
- Claude Code 2.1.295 or later
- The GitHub CLI (`gh`), signed in
- `jq`, which macOS includes from macOS 15 (`brew install jq` on earlier versions)
- A GitHub repository you can push branches to and merge pull requests in

## Quick start

Inside the repository that will use Mentat, run:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope local
```

Then start Claude Code there and ask for a change. After you agree its spec, ask Claude to implement it; it reports `🔔 Ready to merge: #N` when the pull request is ready, and you merge it.

[#693](https://github.com/ericfurspan/mentat/pull/693) shows a finished run.

`--scope local` installs Mentat for that repository only. For a project scope install, updates, or repositories that require approving reviews, see [Setup](docs/setup.md).

## Optional modules

Install any of these with `claude plugin install <module>@mentat`:

| Module | What it does |
| --- | --- |
| `mentat-reviewers` | Outside reviewers for pull requests and second opinions ([setup](docs/setup.md#outside-reviews)) |
| `mentat-lead` | Picks up agreed work another session left |
| `mentat-linear` | Keeps planned work in Linear ([setup](docs/settings.md#agentsmd-lines)) |
| `mentat-public-text` | Blocks GitHub writes holding private text |

## Docs

[Setup](docs/setup.md) · [Settings](docs/settings.md) · [Outside reviewers](plugins/mentat-reviewers/README.md) · [Architecture](docs/architecture.md) · [Decision records](docs/adr/) · [Changelog](CHANGELOG.md)

## License

MIT. Skills' `CREDITS.md` files credit their sources; some hold third-party licenses.
