# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Upgrade notes

- **Breaking:** one settings file. The checkouts folder, the private word list and the kept-branches switch are read only from `~/.config/mentat/config.json` ([the settings file](docs/settings.md#the-settings-file)), and the old files are no longer read. Upgrading from v1.0.0, move each into its key, then delete the old file: the folder `~/.config/mentat/checkouts-folder` names becomes `MENTAT_CHECKOUTS_FOLDER`; each line of `~/.config/mentat/private-words` becomes one string of `MENTAT_PRIVATE_WORDS` (a tab in a line is fine); and a `~/.config/mentat/warn-kept-branches` file becomes `"MENTAT_WARN_KEPT_BRANCHES": true`. Until then `mentat-git` refuses every repository, the public-text checks match no private word and the kept-branches check is off; `mentat check` warns while an old file is left and its key is unset. When the settings file is invalid (malformed, a value of the wrong type, or a key set twice), every check fails closed: `mentat-git` refuses its steps, the `mentat-public-text` hook refuses a listed write and the publish check holds the comment, where an unreadable list used to count as empty.
- Inbox triage: `/mentat-linear:triage` is removed (see Removed below); settle Inbox items in chat.
- Codex and Antigravity installs: if you installed Mentat into Codex or Antigravity from this repository, remove that install; Mentat installs as a Claude Code plugin (see Removed below).

### Changed

- The Ready gate runs `mentat ready <N> --head <commit>` (or `mentat-git ready` in a sandbox), which passes only on an unmoved head with an eligible finished review, CI passed or none, an owner review not missing and the Decisions and Risks section, and records a timestamped Ready check in the Mentat comment, shown as `Ready at <sha7>: independent review (<names>)` or a same-model review; the Status line goes Ready only after it passes. The new read-only `mentat stats [--limit <n>]` prints hours to the first Ready check, reviewed heads and blocking reviews followed by a new head for recent merged pull requests. Planning asks only what changes goals, scope, risk, cost, the Done checks or a one-way door, lists the rest as numbered `Assumed` lines, and one yes on the draft and its fingerprint settles them, with no separate intent playback ([0049](docs/adr/0049-ready-is-a-recorded-check-and-planning-takes-one-yes.md)).
- Mentat keeps its build records and reviews on a pull request in one comment, `## Mentat review`, which it edits: a table of who built which commits, with the model and effort `mentat build-record` now takes as `--model` and `--effort`, then the newest review, then the rest under History. Separate comments on older pull requests are still read.
- `mentat review --outside` runs one outside reviewer per pull request, taking turns by pull request number, and every eligible one when the change is security-sensitive (it touches access, tokens or the sandbox) or with the new `--all`, which `mentat-git review --outside` takes too; it prints which rule chose.
- Backlog items follow common tracker practice: an imperative title naming the change, never the symptom, and a description giving the problem and whom it affects, the outcome wanted and, once known, testable acceptance criteria.
- Specs have a One-way doors section listing the decisions that are hard to undo, or None, each with the recommended choice and its main alternative; the final yes shows it first, so the maintainer's yes covers those items by name.
- The architecture page is shorter and ends in a guardrails table: each rule code enforces, where, and the test that checks it. The settings page names only Claude Code's settings.
- The outside reviewers page now lives in the reviewers module's README, `plugins/mentat-reviewers/README.md`.

### Removed

- The invariants page, whose code-enforced rows moved to the architecture page's guardrails table and whose other rows restated the rules and skills; the rules' paragraph on naming pull requests and items in chat; and the word caps on the setup page and the module descriptions.
- **Breaking:** Inbox triage (`/mentat-linear:triage`), which ran one maintainer's own channel readers; the Inbox stage and its outcomes stay ([0048](docs/adr/0048-inbox-triage-leaves-mentat.md)). ([#683](https://github.com/ericfurspan/mentat/pull/683))
- The pre-1.0 upgrade sections of the settings and reviewers pages, and `mentat check`'s warnings for the no-longer-read `reviewer-settings`, `git-repos` and `publish-repos` files. ([#683](https://github.com/ericfurspan/mentat/pull/683))
- **Breaking:** the second opinion's `--lead` option. `mentat second-opinion` and `mentat-git second-opinion` assume Claude leads, never ask Claude, and refuse `--lead` as a usage error (exit 64); `MENTAT_REVIEW_MODEL` and `MENTAT_CLAUDE_PATH` now set only the local pull request review. If you call either command directly, drop `--lead`, and update the core plugin and the `mentat-reviewers` module together.
- **Breaking:** The grill skill (`mentat-lead:grill`); planning's own interview covers it ([0047](docs/adr/0047-the-grill-is-removed.md)). The glossary and its check. ([#682](https://github.com/ericfurspan/mentat/pull/682))
- **Breaking:** The Codex and Antigravity plugin manifests and the Codex plugin catalog, which no Mentat code read; Mentat installs only as a Claude Code plugin. ([#677](https://github.com/ericfurspan/mentat/pull/677))

## [1.0.0] - 2026-12-12

### Upgrade notes

One line per breaking change below, with its steps.

- Planning command: type `/mentat:plan`; the old command is gone (see Removed below).
- Planning: nothing to do; remove `MENTAT_PLAN_CHECK_MODEL` if you set it, as it is ignored.
- Outside reviewers: list them, with each one's command, in `~/.config/mentat/config.json` (a list committed in a repository's `.claude/settings.json` now only narrows it); a repository that should send no diffs out commits `"env": {"MENTAT_REVIEWERS": "off"}` in `.claude/settings.json` on origin's default branch before its next outside review, since a setting on any other branch, a pull request's included, does not count.
- Review settings: move what `~/.config/mentat/reviewer-settings` held into `~/.config/mentat/config.json` as JSON, then delete the old file.
- Repository lists: put the absolute path of the one folder your checkouts are in into `~/.config/mentat/checkouts-folder`, then delete `~/.config/mentat/git-repos` and `~/.config/mentat/publish-repos` if they exist. The agent account needs push access to each repository it writes to.
- Git hooks: Mentat turns its git hooks on for agents itself. Remove a hand-made setup's Mentat `GIT_CONFIG_*` entries from your settings, renumber the remaining `GIT_CONFIG_KEY_`/`VALUE_` pairs from 0 with no gaps, set `GIT_CONFIG_COUNT` to their number, and delete your copy of `git-hooks/` once every session started before then has ended.
- Orchestrator: let orchestrated work finish before updating, then move any live entries of its leftover store into your tracker.
- Antigravity reviewer adapter: remove `MENTAT_ANTIGRAVITY_RUNNER`; to keep its runner, list `antigravity` and set `MENTAT_REVIEWER_ANTIGRAVITY_COMMAND` to it.
- Sandboxed pushes and pull requests: use `mentat-git push` and `mentat-git pr` in place of the removed command (see Removed below).

### Added

- Codex and Antigravity can install the core plugin and the Linear and lead modules from this repository. ([#636](https://github.com/ericfurspan/mentat/pull/636))
- When Codex or Antigravity leads, second opinions also come from Claude, and the leading model's own reviewer is left out. ([#637](https://github.com/ericfurspan/mentat/pull/637))
- Sandboxed agents commit, make worktrees, fetch and push in your checkouts through `mentat-git`, staging their changes with `mentat-stage`. ([#602](https://github.com/ericfurspan/mentat/pull/602), [#605](https://github.com/ericfurspan/mentat/pull/605), [#612](https://github.com/ericfurspan/mentat/pull/612), [#623](https://github.com/ericfurspan/mentat/pull/623), [#627](https://github.com/ericfurspan/mentat/pull/627), [#629](https://github.com/ericfurspan/mentat/pull/629))
- A lead in a sandbox can fetch, make and remove worktrees, merge the default branch in, push, write pull requests, follow CI, record builds and wait for merges through `mentat-git`. ([#643](https://github.com/ericfurspan/mentat/pull/643), [#645](https://github.com/ericfurspan/mentat/pull/645), [#646](https://github.com/ericfurspan/mentat/pull/646), [#647](https://github.com/ericfurspan/mentat/pull/647), [#650](https://github.com/ericfurspan/mentat/pull/650))
- A lead in a sandbox can get Claude's local review, the outside review and second opinions through `mentat-git`. ([#657](https://github.com/ericfurspan/mentat/pull/657), [#659](https://github.com/ericfurspan/mentat/pull/659), [#660](https://github.com/ericfurspan/mentat/pull/660))
- The `mentat-lead` module's `lead` skill hands a repository's agreed work from one agent to another, and `mentat takeover` checks the branch before another session goes on with it. ([#601](https://github.com/ericfurspan/mentat/pull/601), [#603](https://github.com/ericfurspan/mentat/pull/603))
- Where the `mentat-lead` module is on, a request to implement work also takes over an item of that work another session left, without a separate take-over line, when `mentat takeover --idle` and the other checks find it idle for 2 hours with nothing unpushed. ([#674](https://github.com/ericfurspan/mentat/pull/674))
- Once you ask for agreed work, a lead on a host that can start sessions starts one fresh implementation session per batch and repository, from a brief. ([#656](https://github.com/ericfurspan/mentat/pull/656))
- `mentat wait-merge` lets a session notice a merge itself and go on with the after-merge steps. ([#621](https://github.com/ericfurspan/mentat/pull/621), [#634](https://github.com/ericfurspan/mentat/pull/634))
- Build records name the agents that made a pull request's newest commits, folded under one "Built by" line, and only an agent that did not make a round's commits reviews it. ([#604](https://github.com/ericfurspan/mentat/pull/604), [#613](https://github.com/ericfurspan/mentat/pull/613), [#658](https://github.com/ericfurspan/mentat/pull/658))
- A CI check GitHub never started, or a failed one that passes on the default branch, is rerun once without asking. ([#584](https://github.com/ericfurspan/mentat/pull/584), [#616](https://github.com/ericfurspan/mentat/pull/616))
- A hook denies commands that skip git hooks. ([#594](https://github.com/ericfurspan/mentat/pull/594))
- `mentat worktree branch` now sweeps first: it removes clean, idle local worktrees whose exact branch tip was merged, with their branches, including ones other sessions left. ([#666](https://github.com/ericfurspan/mentat/pull/666))
- The `mentat fingerprint` and `mentat worktree` commands do the build's spec fingerprint and branch and checkout checks. ([#531](https://github.com/ericfurspan/mentat/pull/531))
- An invariant checklist, `docs/invariants.md`, lists the guardrails each change to Mentat's instructions is reviewed against. ([#534](https://github.com/ericfurspan/mentat/pull/534))

### Changed

- Planning is `/mentat:plan` again. ([#546](https://github.com/ericfurspan/mentat/pull/546))
- **Breaking:** Planning is now a short interview, one private draft and a checked final yes before a spec is published, with a second opinion only when you ask for one or a real doubt needs it. ([#669](https://github.com/ericfurspan/mentat/pull/669), [#671](https://github.com/ericfurspan/mentat/pull/671))
- **Breaking:** Outside reviewers are listed once in the settings file for every repository, and each one but Codex runs a command you name. A list a repository commits no longer runs on its own. A repository that committed no list now sends its diffs to every reviewer the settings file lists, until it commits `MENTAT_REVIEWERS=off` on its default branch. ([#668](https://github.com/ericfurspan/mentat/pull/668))
- **Breaking:** Review settings now live in one JSON file, `~/.config/mentat/config.json`. The old `reviewer-settings` file is no longer read; `mentat check` names it. ([#667](https://github.com/ericfurspan/mentat/pull/667))
- **Breaking:** `mentat-git` works in every repository directly inside the one folder `~/.config/mentat/checkouts-folder` names, replacing the `git-repos` and `publish-repos` lists, which are no longer read. It writes only to a repository GitHub reports the agent account can push to, read right before each write. ([#673](https://github.com/ericfurspan/mentat/pull/673))
- **Breaking:** Mentat turns its git hooks on for agents' `git` itself, replacing a hand-made setup. ([#578](https://github.com/ericfurspan/mentat/pull/578))
- Mentat reaches GitHub through one transport, and a write made with Mentat's stored tokens goes only to a repository they can push to, and a title or body naming a private word is refused unless the repository is private. ([#638](https://github.com/ericfurspan/mentat/pull/638), [#642](https://github.com/ericfurspan/mentat/pull/642), [#673](https://github.com/ericfurspan/mentat/pull/673))
- Rules, skills and agent files speak to whichever agent leads, not only Claude Code. ([#641](https://github.com/ericfurspan/mentat/pull/641))
- Outside reviewers share one schedule and one time limit. ([#536](https://github.com/ericfurspan/mentat/pull/536))
- The rules, skills and agent prompts are much shorter, and keep only what no hook, test or command enforces. ([#536](https://github.com/ericfurspan/mentat/pull/536), [#546](https://github.com/ericfurspan/mentat/pull/546), [#538](https://github.com/ericfurspan/mentat/pull/538), [#671](https://github.com/ericfurspan/mentat/pull/671))
- A review exits clean when only non-blocking findings remain, and each pull request gets at most 3 reviewed heads before it stops for you. ([#587](https://github.com/ericfurspan/mentat/pull/587))
- A pull request is Ready after one finished review of its final head by a reviewer that did not implement it; with outside reviewers off or none listed, Claude's review of its own changes counts instead, as a weaker review the Ready message names. ([#671](https://github.com/ericfurspan/mentat/pull/671))
- Small or related agreed items can share one pull request when you ask, and on an external tracker each agent record is its own append-only comment. ([#662](https://github.com/ericfurspan/mentat/pull/662))
- Items that change the same files can be implemented side by side, and Ready pull requests are tested together. ([#586](https://github.com/ericfurspan/mentat/pull/586))
- Mentat no longer asks you to run manual checks. ([#595](https://github.com/ericfurspan/mentat/pull/595))
- A session another session started asks you its questions only in its own chat; no relayed reply counts as yours. ([#674](https://github.com/ericfurspan/mentat/pull/674))
- A change can add instruction text without cutting the same number of words elsewhere. ([#665](https://github.com/ericfurspan/mentat/pull/665), [#671](https://github.com/ericfurspan/mentat/pull/671))

### Removed

- **Breaking:** The old propose command, with no alias; plan with `/mentat:plan`. ([#546](https://github.com/ericfurspan/mentat/pull/546))
- **Breaking:** The orchestrator, with its state command and its ready-limit setting. ([#559](https://github.com/ericfurspan/mentat/pull/559))
- **Breaking:** The plan checker agent and the `MENTAT_PLAN_CHECK_MODEL` setting. ([#669](https://github.com/ericfurspan/mentat/pull/669))
- **Breaking:** The Antigravity reviewer adapter and the `MENTAT_ANTIGRAVITY_RUNNER` setting. ([#668](https://github.com/ericfurspan/mentat/pull/668))
- **Breaking:** The `mentat publish` command. A sandboxed agent pushes and writes pull requests with `mentat-git push` and `mentat-git pr`. ([#675](https://github.com/ericfurspan/mentat/pull/675))
- The Grok reviewer. ([#558](https://github.com/ericfurspan/mentat/pull/558))

### Fixed

- A direct `mentat wait-merge` in a sandbox exits at once and names the `mentat-git` step to use when its sandbox check fails, and a GitHub Enterprise sign-in is accepted. ([#655](https://github.com/ericfurspan/mentat/pull/655))
- Outside reviews by Codex and Antigravity run again with an earlier core. ([#661](https://github.com/ericfurspan/mentat/pull/661))
- The merge hook denies quoted flags, API merge routes, MCP merge tools and merge paths held in variables. ([#539](https://github.com/ericfurspan/mentat/pull/539), [#545](https://github.com/ericfurspan/mentat/pull/545))
- The git hooks scan pushed commit and tag messages for secrets. ([#543](https://github.com/ericfurspan/mentat/pull/543))
- A `mentat-reviewers` command run with a core of another version says so and how to update both, instead of only naming the missing file.

### Known limits

- No automatic failover between reviewers: `mentat review --outside` starts no other reviewer in place of one that does not finish. The session may rerun it or another eligible reviewer within the 3-head budget; with no independent review finished, the pull request stops as Not reviewed.
- `mentat takeover` reads origin's branch as last fetched and never fetches itself, so it does not see a push made after that fetch.

[Unreleased]: https://github.com/ericfurspan/mentat/compare/v1.0.0...HEAD
[1.0.0]: https://github.com/ericfurspan/mentat/releases/tag/v1.0.0
