# Settings

Every Mentat setting but those only the [settings file](#the-settings-file) holds is an environment variable, set where the host leading the session reads it. In Claude Code, that is the `env` block of its settings: your user settings file for your own values, a project's `.claude/settings.json` for a repository's. In Codex, it is the `set` table of `[shell_environment_policy]` in `~/.codex/config.toml`. In another host, it is the environment that host gives the commands it runs. A setting set but empty counts as unset and uses its default, except `MENTAT_REVIEW_TIMEOUT_SECONDS`, which refuses it. One is read only from the repository: `MENTAT_REVIEWERS`, from the `env` block of `.claude/settings.json` committed on origin's default branch, and only when that same file turns the `mentat-reviewers` module on (`"enabledPlugins": {"mentat-reviewers@mentat": true}`, which a `--scope project` install writes); your environment, user and local settings, other branches and a user-scope install of the module never count for it.

The review model setting `MENTAT_REVIEW_MODEL` takes a model `claude --model` accepts, such as `opus`. The subagent model settings, `MENTAT_PLAN_CHECK_MODEL` and `MENTAT_BUILDER_MODEL`, are per host: each keeps its key on every host and takes a model the host leading the session accepts for its subagents, set where only that host reads it. For Claude Code that is a short model name, such as `opus`, not a full model ID, in the `env` block of its settings. Unset or empty, the call sets no model and the implementer and plan checker, which also runs the proposal check on a recommendation before it is asked, run on the session's model: their agent files pin none. `MENTAT_CODEX_MODEL` names a model Codex accepts. A model outside your plan bills credits or fails.

| Key | What it does | Default | Empty value |
| --- | --- | --- | --- |
| `MENTAT_REVIEW_MODEL` | The model of the local Claude review (`mentat review`) and of Claude's second opinion (`mentat second-opinion --lead` naming another model): a model `claude --model` accepts, such as `opus`. | `opus` | The default. |
| `MENTAT_REVIEW_TIMEOUT_SECONDS` | The one time limit, in seconds, of every reviewer: the local Claude review, each outside reviewer in `mentat review --outside` and each in `mentat second-opinion`. A whole number of 1 or more; any other value, set but empty included, exits 64. | `1800` | Refused: exits 64. |
| `MENTAT_REVIEWERS` | The outside reviewers that `mentat review --outside` and `mentat second-opinion` run, in parallel: names separated by commas or whitespace, each the name of a reviewer the `mentat-reviewers` module ships. Ships: `codex`, `antigravity`. Read only from the repository, as above: no outside reviewer runs unless the same committed file also turns the module on (`"enabledPlugins": {"mentat-reviewers@mentat": true}`); a user-scope install does not count. A repository with the module on there runs no outside reviewer until it sets this. | Off: no outside reviewer runs. | Off. |
| `MENTAT_CODEX_MODEL` | The model Codex runs, in reviews (`mentat review --outside`) and second opinions: a model on [Codex's model list](https://learn.chatgpt.com/docs/models). Read only from the [settings file](#the-settings-file). Not checked and with no fallback: a failed Codex run names the model asked for, and a review record whose Codex ran another model adds `(asked for <model>)`. | Off: Codex runs its own default model. | Off. |
| `MENTAT_ANTIGRAVITY_RUNNER` | The runner the `antigravity` reviewer runs, in reviews and second opinions: the absolute path of an executable file, never looked up on `PATH`, with `~` not expanded. Its contract: [Antigravity runner](#antigravity-runner). | Off: the `antigravity` reviewer does not finish, saying why. | Off. |
| `MENTAT_CLAUDE_PATH` | The `claude` program `mentat-git review` and `mentat-git second-opinion` run: the absolute path of an executable file, with `~` not expanded. Read only by `mentat-git`, from the [settings file](#the-settings-file); `mentat review` runs the `claude` on its `PATH`. | `claude` | The default. |
| `MENTAT_PLAN_CHECK_MODEL` | The model of the plan check and of the proposal check (`skills/plan/decisions.md`): a model the leading host accepts, set for that host only, such as `opus` in Claude Code's settings. | The session's model. | The default. |
| `MENTAT_GIT_HOOKS` | Whether agents' `git` runs Mentat's [git hooks](setup.md#git-hooks), which Mentat turns on from each session's start. Unset, they are on when `gitleaks` and `jq` are installed and no hooks path is set. `off`: Mentat does not turn them on; a `GIT_CONFIG_*` entry already in your settings still applies. `on`: also in place of a global or system `core.hooksPath`. A hooks path in `GIT_CONFIG_*` entries is always left alone. Any other value is the default. | `auto` | The default. |
| `MENTAT_BUILDER_MODEL` | The model of every implementer run: an implementation, a CI fix and a review fix. A model the leading host accepts, set for that host only, such as `opus` in Claude Code's settings. | The session's model. | The default. |

`mentat second-opinion` runs every listed, available reviewer on an idea. `--lead <name>` names the model leading the session, `claude` (the default), `codex` or `antigravity`: its own reviewer is left out, and unless it is `claude`, Claude also judges the idea, first, through the local review's runner, read-only and offline. A `claude` in `MENTAT_REVIEWERS` is left out.

## The settings file

`~/.config/mentat/config.json`, in the home folder of whoever reads it (`$HOME` for `mentat`, your account's own for `mentat-git`, never `XDG_CONFIG_HOME`), is one JSON object read as data with `jq`. Its keys are `MENTAT_REVIEW_MODEL`, `MENTAT_REVIEW_TIMEOUT_SECONDS`, `MENTAT_CLAUDE_PATH` and `MENTAT_CODEX_MODEL` (which the `mentat-reviewers` module declares, so without the module beside `mentat` it is refused as unknown), each at most once, each taking what its row above takes: a model or a path as a string (an empty string is unset), the time limit as a whole number from 1 to 999999999. For example:

```json
{"MENTAT_REVIEW_MODEL": "opus", "MENTAT_CODEX_MODEL": "gpt-5.5"}
```

`MENTAT_CODEX_MODEL` is read only from this file, by `mentat` and `mentat-git` alike. `mentat` checks the whole file but keeps `MENTAT_REVIEW_MODEL` and `MENTAT_REVIEW_TIMEOUT_SECONDS` as environment settings; `mentat-git` reads all four from this file alone, never from its caller's environment or a repository's files, and `MENTAT_CLAUDE_PATH` is read only by it. No file leaves every default. Each review and second opinion, and `mentat-git status`, refuses when `jq` is missing (`mentat-git` looks it up on its own fixed `PATH`, which `mentat check` tests) or the file is a symlink, in a folder that resolves anywhere but that home's own `.config/mentat`, unreadable, over 65536 bytes, not valid JSON or anything but one object, or holds another key, a key twice, a value of the wrong type, one its key does not take, or a control character; the message names the key, or `jq`'s line and column, never a value. `mentat-git` takes no Antigravity runner from it, so through `mentat-git` the `antigravity` reviewer does not finish.

## Antigravity runner

Listed, `antigravity` reviews beside Codex through the runner `MENTAT_ANTIGRAVITY_RUNNER` names, which keeps this contract:

- Arguments: `<runner> --question <file> <repository folder>`.
- Exit 0: it prints `agy conversation: <id>` with `<id>` a lowercase UUID, a blank line, then the reply.
- Exit 3: it prints one `no answer: <reason>` line. These are its fixed words; other reasons have none:
  - `no answer: usage quota reached`: it found a usage quota named; this wins over any other reason.
  - `no answer: timeout`: its own time limit passed.
  - `no answer: guard check failed: <capabilities>`
  - `no answer: guard check could not run: <why>`
- Exit 4: it prints one `violation: <what>` line.
- It stops its own children and exits within two seconds of a termination signal.
- Antigravity's read-only guarantee is the runner's; Mentat ships no runner.

## Other choices

These are not environment variables:

- `~/.config/mentat/warn-kept-branches`: when this file exists, `mentat check` warns if the repository keeps head branches after merge.
- `~/.config/mentat/git-repos`: the repositories `mentat-git` works in, one main checkout's absolute path per line with blank lines and `#` comments skipped, read from your account's own home folder, never `$HOME`. A missing, unreadable, empty or invalid file refuses every repository, and so does a file that is a symlink or whose folder `~/.config/mentat` resolves anywhere but your home's own `.config/mentat` (a symlink at `~/.config` or `~/.config/mentat`; a home itself reached through a symlink is fine). Add a repository only once no sandbox can write its git folder, and remove its line when you remove its checkout.
- `~/.config/mentat/private-words`: the private word list, one word per line. The publish check `mentat review` runs before it posts, `mentat publish`, `mentat-git push`, `mentat-git pr` and the `mentat-public-text` module's hook refuse text that holds one; `mentat publish` also fails closed when the file exists and is unreadable, `mentat-git` when it is missing or unreadable (an empty file is fine), and `mentat check` warns when the list misses a private repository you can reach.
- `~/.config/mentat/publish-repos`: the GitHub repositories `mentat publish`, `mentat-git push` and `mentat-git pr` may write to, one exact `owner/repo` per line with blank lines and `#` comments ignored. Wildcards and malformed entries are refused, and a missing, unreadable, empty or invalid file refuses every repository; all always read their token from the macOS Keychain generic-password service `mentat-publish-github`.
- An agent in a sandbox commits in two steps: inside its sandbox it runs `mentat-stage [<worktree>]`, which stages every change as `git add -A` would, with the repository's ignore rules and your own ignore file as far as the sandbox lets git read them, writes the tree's new objects as a pack to the worktree's `.mentat-stage/stage.pack` and prints `--tree <id> --base <commit>`; then it runs `mentat-git commit <worktree> --tree <id> --base <commit>` outside the sandbox, which commits that tree and never reads the worktree's files. From your own git config `mentat-git` reads only your identity (`user.name` and `user.email`).
- `mentat-git review` and `mentat-git second-opinion` take their settings from the [settings file](#the-settings-file) in your account's own home folder, never `$HOME`, and run `claude`, or with `--outside` and in a second opinion each outside reviewer's tool, with your home folder for its sign-in.
- `mentat-git push` and `mentat-git pr`, which a sandboxed agent runs outside its sandbox, read both lists from your account's own home folder, never `$HOME`, push only from a worktree `mentat-git worktree <branch> --agent <name>` made for that agent and branch, and open or write to a pull request only for a branch no other agent owns; none merges. `mentat publish` stays until every sandboxed agent has moved to them.

## AGENTS.md lines

Mentat reads from a repository's `AGENTS.md`:

- Where the backlog lives: ``The external backlog is the Linear project `<name>`, in team `<team>`.`` (needs `mentat-linear`; when `AGENTS.md` names no external backlog, the backlog is GitHub issues)
- The one test command: ``The one test command is `<command>`.``
- A `## Code Review Rules` section, the rules reviewers apply.

Moving a backlog to Linear: [steps](../plugins/mentat-linear/skills/linear/SKILL.md#moving-to-linear).

## Module commands

- `/mentat-linear:triage [project ... | all] | <id> ... | brainstorm <text or link>`: any backlog's Inbox triage (`mentat-linear`).

## Breaking changes

- `/mentat-lead:orchestrate`, `mentat state` and `MENTAT_READY_LIMIT` are removed: each session is one you started and talk to directly. Let running orchestrated work (an orchestrator, an implementation session it started, or a session that owns an open pull request's review or after-merge steps) finish before updating. A leftover state store (`mentat/state.json` in the git common directory) and orchestrate-notes.md are not read: move their live entries into the tracker, then delete them.
- retro is removed.
- Mentat turns its git hooks on for agents' `git` itself. To switch from a hand-made setup, remove its Mentat `GIT_CONFIG_*` entries from your settings, renumber the remaining `GIT_CONFIG_KEY_`/`VALUE_` pairs from 0 with no gaps, set `GIT_CONFIG_COUNT` to their number, and delete the copy of `git-hooks/` only once every session started before that has ended.
- `mentat-reviewers` needs a list: `"env": {"MENTAT_REVIEWERS": "codex"}`, read only from the default branch's `.claude/settings.json`, which must also turn the module on: `"enabledPlugins": {"mentat-reviewers@mentat": true}`, as a `--scope project` install writes; a user-scope install does not count.
- `~/.config/mentat/reviewer-settings` is no longer read, and `mentat check` warns while it exists: move its settings into `~/.config/mentat/config.json` as JSON ([the settings file](#the-settings-file)), then delete it. `MENTAT_CODEX_MODEL` set in your environment is ignored: set it in that file. `MENTAT_ANTIGRAVITY_RUNNER` has no place there, so `mentat-git` runs no Antigravity review.
- `MENTAT_FIRST_REVIEW_MODEL` and `MENTAT_REVIEW_ROUNDS` are retired and ignored if still set: every local Claude review uses `MENTAT_REVIEW_MODEL`, and the review budget is fixed at 3 distinct reviewed heads per pull request.
- `MENTAT_PUBLISH_REPOS` and `MENTAT_PUBLISH_KEYCHAIN_SERVICE` are retired and ignored if still set: move the repository allowlist into `~/.config/mentat/publish-repos` (one exact `owner/repo` per line); a custom Keychain item name is no longer supported (`mentat publish` always reads `mentat-publish-github`).
