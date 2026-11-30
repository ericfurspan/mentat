# Setup

Setup beyond the README's Quick start: a team install, approving reviews, updates and removal, outside reviews with Codex, and the optional git hooks.

Mentat's scripts also need `jq`, which macOS includes from macOS 15. On earlier versions, install it with `brew install jq`.

## Team install

To turn Mentat on for everyone in a repository, install it at project scope in your clone, then commit the `.claude/settings.json` it writes:

```bash
claude plugin install mentat --marketplace ericfurspan/mentat --scope project
```

The committed file turns Mentat on for collaborators but does not install it for them: each runs the same command once in their own clone. To turn Mentat on in every repository on your machine instead, use `--scope user`.

A `--scope local` install, as in the Quick start, writes `.claude/settings.local.json`, which holds your own settings only. Keep it out of commits, for example by adding it to `.gitignore`.

## Approving reviews

GitHub does not let you approve your own pull request. Claude opens pull requests with your `gh` sign-in, so if your repository requires an approving review before merge, sign `gh` in as a separate GitHub account for Mentat's work.

## Updates and removal

Update with the scope you installed at:

```bash
claude plugin marketplace update mentat
claude plugin update mentat@mentat --scope <scope>
```

Or have Claude Code do it for you: run `/plugin`, open the marketplaces list, select `mentat` and turn on auto-update, which is off by default for marketplaces other than Anthropic's own ([Claude Code docs](https://code.claude.com/docs/en/plugins/install)).

Either way, read the [breaking changes](settings.md#breaking-changes) first, start a new Claude Code session afterwards (a running one keeps the version it loaded), and refresh your copy of the [git hooks](#git-hooks) if Mentat reports it changed (step 5). Modules update the same way, by their own names, such as `mentat-reviewers@mentat`.

Remove Mentat with `claude plugin uninstall mentat@mentat --scope <scope>`.

## Outside reviews

The `mentat-reviewers` module runs outside reviewers, today Codex, on each pull request once Claude's review leaves nothing to fix. It runs only with all three of these:

1. The module installed at project scope, with the `.claude/settings.json` it writes committed on the default branch:

   ```bash
   claude plugin install mentat-reviewers@mentat --scope project
   ```

2. `"MENTAT_REVIEWERS": "codex"` in the `env` block of that same committed file ([Settings](settings.md)).
3. The Codex CLI, installed and signed in as the next section says.

## Codex outside the home folder

The Codex reviewer needs a Codex CLI whose `codex exec` accepts `--ignore-rules`, such as 0.172.0, the version CI tests. With a Codex whose `codex exec --help` does not list the flag, every Codex run fails, so upgrade it.

Install the Codex CLI into a prefix outside `$HOME`, such as Homebrew's:

```bash
npm install -g --prefix "$(brew --prefix)" @openai/codex
```

`node` needs an install prefix outside `$HOME` too, because Mentat's Codex profile cannot read it inside `$HOME`. Without Homebrew, replace `$(brew --prefix)` with any absolute prefix that is outside `$HOME` and does not contain it, such as `/usr/local`.

Check that the executables selected from `PATH` resolve to the intended Codex and Node installations:

```bash
codex_bin=$(command -v codex) && node_bin=$(command -v node) && realpath "$codex_bin" "$node_bin"
```

Sign in with `codex login`.

## Git hooks

The hooks in `git-hooks/` refuse likely secrets (in staged changes, outgoing commits and commit or tag messages) and non-local default-branch pushes (and the first branch pushed to a remote with none), then run the repository's own hooks except `reference-transaction` and `post-index-change`.

The hooks are nets for mistakes by agents' `git` only, not a security boundary, and your own `git` outside Claude Code is unchanged. For agents' `git`, your global `core.hooksPath` no longer runs; after Mentat's checks, only the repository's own hooks run (its local `core.hooksPath`, else `.git/hooks`).

1. Install `gitleaks` and `jq`:

   ```bash
   brew install gitleaks jq
   ```

2. Find the installed plugin's `git-hooks/` folder beside its `bin/` and copy it to a new absolute path outside any repository. Run this in the Claude Code session using the plugin's `mentat` on `PATH`; it prints the folder it copies from:

   ```bash
   dest="$HOME/.config/mentat/git-hooks"
   src=$(mentat_bin=$(command -v mentat) && CDPATH='' cd -P "${mentat_bin%/*}/.." && pwd -P)/git-hooks &&
     printf '%s\n' "$src" && mkdir -p "${dest%/*}" && cp -Rp "$src" "$dest"
   ```

3. Add the Git entries to the existing `"env"` block in Claude Code's user settings (`~/.claude/settings.json`) or its git-ignored local settings (`.claude/settings.local.json`). Keep the machine-specific path out of committed project settings (`.claude/settings.json`). Keep existing entries, set `GIT_CONFIG_KEY_<n>` to `core.hooksPath` and `GIT_CONFIG_VALUE_<n>` to the absolute `<copy>/hooks` path, and raise `GIT_CONFIG_COUNT` from `<n>` to `<n> + 1`. With no existing entries, use index `0` and a count of `"1"`. Mentat's entry must be the last `core.hooksPath` among the `GIT_CONFIG_*` entries (the highest index), which adding it at index `<n>` and raising the count gives. This example keeps an existing index-`0` entry and adds index `1`:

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

4. Start a new Claude Code session, where agents' `git` runs with these entries, and run in it:

   ```bash
   git config core.hooksPath
   mentat check
   ```

   `git config` prints the path git uses, which should be the copy's `hooks` path. `mentat check` reports the guards' state, including that the git hooks in `<copy>` are installed and current.

5. This step is only for a copy you made. When `git config core.hooksPath` shows a path you did not add, such as one an administrator's managed settings set, leave it: whoever installed it updates it.

   Refresh your copy only when `mentat check` or the session's `Mentat PROBLEM` line reports its hook files missing or changed, which a plugin update can cause. Run the refresh in a Claude Code session started after the update, since a running session's `mentat` still points at the old version, and between agents' tasks. Set `dest` to the folder you copied to in step 2. The command builds the new copy in full beside the old one and swaps it in only then, so a failed copy leaves the old one in place and in use, and rerunning it after an interrupted run is safe:

   ```bash
   dest="$HOME/.config/mentat/git-hooks"
   src=$(mentat_bin=$(command -v mentat) && CDPATH='' cd -P "${mentat_bin%/*}/.." && pwd -P)/git-hooks &&
     printf '%s\n' "$src" &&
     rm -rf "$dest.new" && cp -Rp "$src" "$dest.new" && rm -rf "$dest.old" &&
     { [ ! -e "$dest" ] || mv "$dest" "$dest.old"; } && mv "$dest.new" "$dest" && rm -rf "$dest.old"
   ```

   Then run step 4's `mentat check` again.
