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

By default Claude reviews each pull request in a fresh session that did not write it, and the Ready check records that review as same-model. With the `mentat-reviewers` module, the outside reviewers you list review a pull request Claude built instead of Claude, never one recorded as having built the change, so the Ready check records an independent review. Install it at project scope:

```bash
claude plugin install mentat-reviewers@mentat --scope project
```

Then list the reviewers in `~/.config/mentat/config.json`, as `"MENTAT_REVIEWERS": [...]`, and set each one up as [Outside reviewers](../plugins/mentat-reviewers/README.md) says. A repository may commit `"env": {"MENTAT_REVIEWERS": "off"}` in its `.claude/settings.json` on the default branch to send nothing out. `mentat reviewers` says whether each listed reviewer is available, and why not.

## Git hooks

Mentat's git hooks refuse likely secrets in agents' commits and pushes, and agents' pushes that update a remote's default branch (except a fast-forward to a repository you list, below) or give a remote with no branches its first branch (a local path or `file://` URL is exempt), then run the repository's own hooks, except `reference-transaction` and `post-index-change`. They apply to agents' `git` only; your own `git` is unchanged.

Install `gitleaks`, which they use to find likely secrets, and they are on from your next session:

```bash
brew install gitleaks
```

They also need `jq`, a JSON tool in macOS 15 and later ([earlier versions](../README.md#requirements)).

To see whether they are on, and why not, run `mentat check` in a Claude Code session.

To let agents push straight to the default branch of a repository no one reviews, such as private notes only agents read, list it in `MENTAT_DIRECT_PUSH_REPOS` in the [settings file](settings.md#the-settings-file), as `owner/name` from its github.com URL, for example `{"MENTAT_DIRECT_PUSH_REPOS": ["octo/notes"]}`. The hooks then take a fast-forward of that repository's default branch, as `git ls-remote --symref` names it, from a clone that has the branch's current tip; a deletion, a rewrite or a first branch stays refused, and the secret scans and the repository's own hooks still run. Such pushes skip the pull request flow, so no review sees them. GitHub redirects a renamed or transferred repository's old URL, so a clone still pushing to the old URL keeps matching the old entry: after a rename or transfer, update each clone's push URL (`git remote set-url`) and replace the old entry with the new `owner/name`. Anything that cannot be read, such as an invalid list or another invalid key in the settings file, lists no repository; `mentat check` says so.

To stop Mentat turning them on, set `MENTAT_GIT_HOOKS` to `off` in the `env` block of your settings. Set it to `on` to use them in place of a global or system `core.hooksPath`. A hooks path in a `GIT_CONFIG_*` entry, such as from managed settings, applies either way.

## Sandboxed agents

`mentat-git` is for agents whose sandbox cannot write a repository's `.git`, such as Codex: they stage inside the sandbox with `mentat-stage`, and `mentat-git` commits, pushes and writes pull requests for them outside it, never merging. Its guarantee holds only once the host blocks the sandbox's own `git` and GitHub writes and runs the installed `mentat-git` outside the sandbox, through the host's own allow rule for it.

It needs these, each in [Settings](settings.md):

- `MENTAT_CHECKOUTS_FOLDER` in the [settings file](settings.md#the-settings-file): the folder holding the repositories it works in, each directly inside it. Name a folder no sandbox can write, holding only checkouts whose git folders no sandbox can write ([Other choices](settings.md#other-choices)).
- `MENTAT_PRIVATE_WORDS` in the settings file: required, as `mentat-git` refuses to push or write pull requests without it; an empty list is fine.
- Two macOS Keychain items ([Other choices](settings.md#other-choices)): service `mentat-read-github`, with the agent's name as account, holding a read-only GitHub token for fetches and reads; and service `mentat-publish-github`, holding the token it pushes and writes pull requests with, which must be able to push to the repository.
- `gitleaks` and `jq` on `mentat-git`'s fixed `PATH`, which its first line sets, since it ignores the caller's; `brew install gitleaks jq` puts them there.

To check it, run `mentat check` in a Claude Code session, which reports the checkouts folder, the private word list and `jq` on that `PATH`. Then, from a checkout in the folder, read a pull request through the gate:

```bash
mentat-git pr view <N> --agent <name> --json state
```
