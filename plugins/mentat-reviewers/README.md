# Outside reviewers

The one page that names specific reviewers, in the `mentat-reviewers` module it documents. Rules, skills and the rest of the docs say "another model" or "a reviewer".

One outside reviewer reviews each pull request beside the local Claude review: the first listed one that is available, and when it stops at its usage quota, the next listed one in its place, in the same run. A security-sensitive change, one touching access (who can push, merge or skip checks), tokens and credentials, or the sandbox (`mentat-git` and the reviewer sandbox adapters), gets the first alone, never the next, unless `MENTAT_SECURITY_REVIEWERS` in the settings file lists the reviewers for such a change: then the first available of that list reviews it, and the next of that list takes its place at its usage quota. Every one in `MENTAT_REVIEWERS` reviews any change with `mentat review --outside --all`. None reviews changes it implemented. All of them give second opinions on plans. They are listed in `~/.config/mentat/config.json` ([the settings file](../../docs/settings.md#the-settings-file)), the same list for every repository; adding or removing one is an edit to that file. With none listed, only the local Claude review runs, and the review is weaker.

```json
{
  "MENTAT_REVIEWERS": ["codex", "my-reviewer"],
  "MENTAT_REVIEWER_MY_REVIEWER_COMMAND": "/opt/review-runner/bin/run"
}
```

A reviewer that stops at its usage quota (Codex's usage limit or spend cap, or a command's `no answer: usage quota reached`) shows `quota` in the outside review, which is not a review. A second listed reviewer, such as your own command, then takes its place on a change that is not security-sensitive. When every reviewer the outside review ran did so, and [`MENTAT_FALLBACK_REVIEW_MODEL`](../../docs/settings.md) is set in the settings file, the local Claude review runs on that model and Ready counts it as a weaker fallback review if no build record of the round names that model.

A name is lowercase letters, digits and hyphens. `mentat reviewers` lists each one that runs here and whether it is available; `mentat check` names each listed reviewer whose command is missing or not executable. A repository may commit `"env": {"MENTAT_REVIEWERS": "off"}` in its `.claude/settings.json` on the default branch to send nothing out, as a committed list with no names also does, or a list of names separated by commas or whitespace to keep only those of the file's names.

The reviewers module has its own adapter for: `codex`. Every other name runs through [its command](#the-command-contract).

## Codex

Codex, OpenAI's coding agent, runs through Mentat's own adapter, read-only under a permissions profile that denies the temporary folders, the home folder outside the install prefixes and the files in the checkout that commonly hold credentials. List `codex`, then install Codex and sign in:

```bash
brew install --cask codex
codex login
```

`mentat reviewers` says whether Codex is available, and why not.

| Key | What it does | Default | Empty value |
| --- | --- | --- | --- |
| `MENTAT_REVIEWER_CODEX_COMMAND` | The Codex program, in the settings file: the absolute path of an executable file, with `~` not expanded. Mentat's own adapter and its profile run it either way. | `codex` | The default. |
| `MENTAT_CODEX_MODEL` | The model Codex runs, in reviews (`mentat review --outside`) and second opinions: a model on [Codex's model list](https://learn.chatgpt.com/docs/models). Read only from the settings file. Not checked and with no fallback: a failed Codex run names the model asked for, and a review record whose Codex ran another model adds `(asked for <model>)`. A model outside your plan bills credits or fails. | Off: Codex runs its own default model. | Off. |

## The command contract

Every listed name but `codex` runs the program `MENTAT_REVIEWER_<N>_COMMAND` names in the settings file, `<N>` the name upper-cased with hyphens as underscores (`my-reviewer` is `MENTAT_REVIEWER_MY_REVIEWER_COMMAND`): the absolute path of an executable file, never looked up on `PATH`, with `~` not expanded. Without one, or when it names no executable file, that reviewer does not finish, and the reason names the key, never the path. A command key for a name not listed is accepted and unused. Keeping the reviewer read-only is the command's job; Mentat ships no command.

- Arguments: `<command> --question <file> <repository folder>`. The folder is a checkout of the commit read; the question file holds the review or the idea, then an end token on its last line, which the reply must quote on a line of its own before its final line. Standard input is empty.
- Exit 0: it prints header lines, a blank line, then the reply. A `model: <name>` header line is recorded with the review; any other header line is ignored, and none is needed.
- Exit 3: it prints one `no answer: <reason>` line. These are its fixed words; other reasons have none:
  - `no answer: usage quota reached`: it found a usage quota named; this wins over any other reason.
  - `no answer: timeout`: its own time limit passed.
  - `no answer: guard check failed: <capabilities>`
  - `no answer: guard check could not run: <why>`
- Exit 4: it prints one `violation: <what>` line; the reply is discarded and the maintainer is told at once.
- Any other exit: the reviewer did not finish.
- It stops its own children and exits within two seconds of a termination signal. `MENTAT_REVIEW_TIMEOUT_SECONDS` bounds it like every reviewer.
