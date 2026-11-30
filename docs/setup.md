# Setup

How to install, update and extend Mentat beyond the README's Quick start.

## Team install

Install Mentat at project scope in your clone:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope project
```

Commit the `.claude/settings.json` it writes, which turns Mentat on for collaborators; each still runs the command once in their own clone. To turn Mentat on in every repository on your machine instead, use `--scope user`. A `--scope local` install writes `.claude/settings.local.json`; keep it out of commits.

## Approving reviews

If your repository requires an approving review and you approve Mentat's pull requests yourself, sign `gh` in as a separate GitHub account for Mentat's work, since GitHub does not let anyone approve their own pull request; another eligible reviewer can approve instead.

## Updates and removal

Update with the scope you installed at:

```bash
claude plugin marketplace update mentat
claude plugin update mentat@mentat --scope <scope>
```

Or turn on auto-update for the `mentat` marketplace in `/plugin` ([Claude Code docs](https://code.claude.com/docs/en/plugins/install)).

Either way, read the [breaking changes](settings.md#breaking-changes) first, start a new Claude Code session afterwards, and refresh your copy of the [git hooks](#git-hooks) if Mentat reports it changed (step 5). Modules update the same way, by their own names, such as `mentat-reviewers@mentat`.

Remove Mentat with `claude plugin uninstall mentat@mentat --scope <scope>`.

## Outside reviews

The `mentat-reviewers` module has Codex review each pull request once Claude's review leaves nothing to fix. It needs:

1. The module installed at project scope, with the `.claude/settings.json` it writes committed on the default branch:

   ```bash
   claude plugin install mentat-reviewers@mentat --scope project
   ```

2. `"MENTAT_REVIEWERS": "codex"` in that file's `env` block on origin's default branch ([Settings](settings.md)).
3. A Codex CLI whose `codex exec` accepts `--ignore-rules`, such as 0.172.0. If `codex exec --help` does not list the flag, upgrade it.
4. Codex installed into a prefix outside `$HOME` that does not contain it, such as Homebrew's:

   ```bash
   npm install -g --prefix "$(brew --prefix)" @openai/codex
   ```

   `node` needs an install prefix outside `$HOME` too, because Mentat's Codex profile cannot read it inside `$HOME`. Without Homebrew, replace `$(brew --prefix)` with any such absolute prefix, such as `/usr/local`. Check that `PATH` selects the intended Codex and Node:

   ```bash
   codex_bin=$(command -v codex) && node_bin=$(command -v node) && realpath "$codex_bin" "$node_bin"
   ```

5. Codex signed in with `codex login`.

## Git hooks

The hooks in `git-hooks/` refuse likely secrets (in staged changes, outgoing commits and commit or tag messages) and non-local default-branch pushes (and the first branch pushed to a remote with none), then run the repository's own hooks except `reference-transaction` and `post-index-change`.

They are a net for agents' `git` only; your own `git` outside Claude Code is unchanged. For agents' `git`, your global `core.hooksPath` and any earlier `GIT_CONFIG_*` hooks path stop running. The repository's own hooks come from one folder: the worktree's `core.hooksPath` if set, else the repository-local one, else `hooks` in git's common directory (usually `.git/hooks`).

1. Install `gitleaks` and `jq`:

   ```bash
   brew install gitleaks jq
   ```

2. In a Claude Code session with the plugin's `mentat` on `PATH`, copy the plugin's `git-hooks/` folder to a new absolute path outside any repository. The command prints the folder it copies from:

   ```bash
   dest="$HOME/.config/mentat/git-hooks"
   src=$(mentat_bin=$(command -v mentat) && CDPATH='' cd -P "${mentat_bin%/*}/.." && pwd -P)/git-hooks &&
     printf '%s\n' "$src" && mkdir -p "${dest%/*}" && cp -Rp "$src" "$dest"
   ```

When an administrator's managed settings already set agents' hooks path, leave it, add no entry and ask whoever set it.

3. Add the Git entries to the `"env"` block of Claude Code's user settings (`~/.claude/settings.json`) or git-ignored local settings (`.claude/settings.local.json`), never to committed project settings (`.claude/settings.json`). Keep existing entries, set `GIT_CONFIG_KEY_<n>` to `core.hooksPath` and `GIT_CONFIG_VALUE_<n>` to the absolute `<copy>/hooks` path, and raise `GIT_CONFIG_COUNT` from `<n>` to `<n> + 1`. With no existing entries, use index `0` and a count of `"1"`. Mentat's entry must be the last `core.hooksPath` entry, at the highest index, which this gives. This example keeps an earlier index-`0` entry you control and adds index `1`:

   ```json
   {
     "env": {
       "GIT_CONFIG_COUNT": "2",
       "GIT_CONFIG_KEY_0": "core.hooksPath",
       "GIT_CONFIG_VALUE_0": "/Users/you/.config/other-tool/hooks",
       "GIT_CONFIG_KEY_1": "core.hooksPath",
       "GIT_CONFIG_VALUE_1": "/Users/you/.config/mentat/git-hooks/hooks"
     }
   }
   ```

4. Start a new Claude Code session and run in it:

   ```bash
   git config core.hooksPath
   mentat check
   ```

   `git config` should print the copy's `hooks` path, and `mentat check` that the git hooks in `<copy>` are installed and current.

5. This step is only for a copy you made. A path you did not add, such as one managed settings set, is left to whoever installed it.

   Refresh only when `mentat check` or the session's `Mentat PROBLEM` line reports hook files missing or changed. Run it in a session started after the update, between agents' tasks, with `dest` set to the folder from step 2. A failed copy leaves the old one in use, and a rerun is safe:

   ```bash
   dest="$HOME/.config/mentat/git-hooks"
   src=$(mentat_bin=$(command -v mentat) && CDPATH='' cd -P "${mentat_bin%/*}/.." && pwd -P)/git-hooks &&
     printf '%s\n' "$src" &&
     rm -rf "$dest.new" && cp -Rp "$src" "$dest.new" && rm -rf "$dest.old" &&
     { [ ! -e "$dest" ] || mv "$dest" "$dest.old"; } && mv "$dest.new" "$dest" && rm -rf "$dest.old"
   ```

   Then run `mentat check` again.
