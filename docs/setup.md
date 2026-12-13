# Setup

Setup beyond the README's Quick start.

## Project scope install

Install Mentat at project scope in your clone, then commit the `.claude/settings.json` it writes:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope project
```

The committed file turns Mentat on for collaborators, and each runs the same command once in their own clone to install it.

## Approving reviews

GitHub does not let you approve your own pull request, so if your repository requires an approving review, sign `gh` in as a separate GitHub account for Mentat's work.

## Updates and removal

Read the [changelog](../CHANGELOG.md) for breaking changes first. Update at the scope you installed at:

```bash
claude plugin marketplace update mentat
claude plugin update mentat@mentat --scope <scope>
```

Or, in `/plugin`'s marketplace list, turn on auto-update for `mentat` or use its Update marketplace action. Modules update the same way, by their own names. Start a new session afterwards.

Remove Mentat with `claude plugin uninstall mentat@mentat --scope <scope>`.

## Outside reviews

The `mentat-reviewers` module has other models review each pull request too. Install it at project scope:

```bash
claude plugin install mentat-reviewers@mentat --scope project
```

Then list the reviewers in `~/.config/mentat/config.json`, as `"MENTAT_REVIEWERS": [...]`, and set each one up as [Outside reviewers](../plugins/mentat-reviewers/README.md) says. A repository may commit `"env": {"MENTAT_REVIEWERS": "off"}` in its `.claude/settings.json` on the default branch to send nothing out. `mentat reviewers` says whether each listed reviewer is available, and why not.

## Git hooks

Mentat's git hooks refuse likely secrets in agents' commits and pushes, and agents' pushes that update a remote's default branch or give a remote with no branches its first branch (a local path or `file://` URL is exempt), then run the repository's own hooks, except `reference-transaction` and `post-index-change`. They apply to agents' `git` only; your own `git` is unchanged.

Install `gitleaks`, which they use to find likely secrets, and they are on from your next session:

```bash
brew install gitleaks
```

They also need `jq`, a JSON tool in macOS 15 and later ([earlier versions](../README.md#requirements)).

To see whether they are on, and why not, run `mentat check` in a Claude Code session.

To stop Mentat turning them on, set `MENTAT_GIT_HOOKS` to `off` in the `env` block of your settings. Set it to `on` to use them in place of a global or system `core.hooksPath`. A hooks path in a `GIT_CONFIG_*` entry, such as from managed settings, applies either way.
