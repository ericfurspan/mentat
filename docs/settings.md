# Settings

Every Mentat setting is an environment variable. Set it in the `env` block of Claude Code's settings: your user settings file for your own values, a project's `.claude/settings.json` for a repository's. A setting set but empty counts as unset and uses its default, except `MENTAT_REVIEW_TIMEOUT_SECONDS`, which refuses it. One is read only from the repository: `MENTAT_REVIEWERS`, from the `env` block of `.claude/settings.json` committed on origin's default branch, and only when that same file turns the `mentat-reviewers` module on (`"enabledPlugins": {"mentat-reviewers@mentat": true}`, which a `--scope project` install writes); your environment, user and local settings, other branches and a user-scope install of the module never count for it.

The review model settings, `MENTAT_REVIEW_MODEL` and `MENTAT_FIRST_REVIEW_MODEL`, take a model `claude --model` accepts, such as `opus`. The subagent model settings, `MENTAT_PLAN_CHECK_MODEL` and `MENTAT_BUILDER_MODEL`, take a short Claude Code model name, such as `opus`, not a full model ID. `MENTAT_CODEX_MODEL` names a model Codex accepts. A model outside your plan bills credits or fails.

| Key | What it does | Default | Empty value |
| --- | --- | --- | --- |
| `MENTAT_REVIEW_MODEL` | The model of the local Claude review (`mentat review`): a model `claude --model` accepts, such as `opus`. | `opus` | The default. |
| `MENTAT_FIRST_REVIEW_MODEL` | The model of each pull request's first local Claude review; if no model runs, the review runs again on the review default. A model `claude --model` accepts, such as `sonnet`. | Off: every round runs on the review model. | Off. |
| `MENTAT_REVIEW_ROUNDS` | The local review rounds a pull request may use; a whole number of 1 or more. A higher limit for one pull request, which the maintainer names in chat or the session takes as its own extra round, is passed to that pull request's runs only (the review skill's `stop.md` "Round limit"). | `5` | The default. |
| `MENTAT_REVIEW_TIMEOUT_SECONDS` | The one time limit, in seconds, of every reviewer: the local Claude review, each outside reviewer in `mentat review --outside` and each in `mentat second-opinion`. A whole number of 1 or more; any other value, set but empty included, exits 64. | `1800` | Refused: exits 64. |
| `MENTAT_REVIEWERS` | The outside reviewers that `mentat review --outside` and `mentat second-opinion` run, in parallel: names separated by commas or whitespace, each the name of a reviewer the `mentat-reviewers` module ships. Ships: `codex`. Read only from the repository, as above: no outside reviewer runs unless the same committed file also turns the module on (`"enabledPlugins": {"mentat-reviewers@mentat": true}`); a user-scope install does not count. A repository with the module on there runs no outside reviewer until it sets this. | Off: no outside reviewer runs. | Off. |
| `MENTAT_CODEX_MODEL` | The model Codex runs, in reviews (`mentat review --outside`) and second opinions: a model on [Codex's model list](https://learn.chatgpt.com/docs/models). Not checked and with no fallback: a failed Codex run names the model asked for, and a review record whose Codex ran another model adds `(asked for <model>)`. | Off: Codex runs its own default model. | Off. |
| `MENTAT_PLAN_CHECK_MODEL` | The model of the plan check: a short Claude Code model name, such as `opus`. | The `plan-checker.md` definition's own model. | The default. |
| `MENTAT_GIT_HOOKS` | Whether agents' `git` runs Mentat's [git hooks](setup.md#git-hooks), which Mentat turns on from each session's start. Unset, they are on when `gitleaks` and `jq` are installed and no hooks path is set. `off`: Mentat does not turn them on; a `GIT_CONFIG_*` entry already in your settings still applies. `on`: also in place of a global or system `core.hooksPath`. A hooks path in `GIT_CONFIG_*` entries is always left alone. Any other value is the default. | `auto` | The default. |
| `MENTAT_BUILDER_MODEL` | The model of every implementer run: an implementation, a CI fix and a review fix. A short Claude Code model name, such as `opus`. | The `builder.md` definition's own model. | The default. |

`mentat second-opinion` runs every listed, available reviewer on an idea.

## Other choices

These are not environment variables:

- `~/.config/mentat/warn-kept-branches`: when this file exists, `mentat check` warns if the repository keeps head branches after merge.
- `~/.config/mentat/private-words`: the private word list, one word per line. The publish check `mentat review` runs before it posts, and the `mentat-public-text` module's hook, refuse text that holds one; `mentat check` warns when the list misses a private repository you can reach.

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
