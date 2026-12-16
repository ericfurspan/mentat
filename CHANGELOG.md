# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Changed

- **Breaking:** `mentat review` and `mentat second-opinion` read `MENTAT_REVIEW_MODEL`, `MENTAT_FALLBACK_REVIEW_MODEL` and `MENTAT_REVIEW_TIMEOUT_SECONDS` only from `~/.config/mentat/config.json` ([the settings file](docs/settings.md#the-settings-file)), as `mentat-git` does, never from the environment. Move any you set in the `env` block of Claude Code's settings into that file; `mentat check` names each one left ([0054](docs/adr/0054-mentat-reads-every-review-setting-from-the-settings-file.md)).
- `mentat review --outside` runs the first listed outside reviewer that is available on every pull request instead of taking turns by pull request number, and when it stops at its usage quota, the next listed one reviews in its place in the same run, so the fallback review runs only when every one is out of usage. A security-sensitive change gets the first alone, and the fallback review when it is out of usage, unless the new `MENTAT_SECURITY_REVIEWERS` in `~/.config/mentat/config.json` lists its own reviewers, which are then tried in its order the same way, on such changes alone; `--all` still runs every one ([0058](docs/adr/0058-the-next-listed-outside-reviewer-takes-the-place-of-one-out-of-usage.md)).

### Added

- With `MENTAT_LOCAL_BACKLOG` on, a repository with no external tracker keeps its new items, their specs, decisions and agent records in a local backlog on your computer instead of public GitHub issues; `mentat item` writes it, and a pull request carries a `Local spec` line in place of an item number ([0054](docs/adr/0054-planning-can-stay-in-local-files.md)).
- `MENTAT_DIRECT_PUSH_REPOS` in `~/.config/mentat/config.json` lists GitHub repositories, as `owner/name`, whose default branch agents may fast-forward directly through the git hooks, such as a private notes repository no one reviews; a deletion, a rewrite and a first branch stay refused, the secret scans and the repository's own hooks still run, and `mentat check` reports a list it cannot use ([0052](docs/adr/0052-listed-repositories-take-a-direct-fast-forward-of-the-default-branch.md)).
- `MENTAT_FALLBACK_REVIEW_MODEL`, off by default: when every outside reviewer the outside review ran on a pull request stops at its usage quota, which the outside review now posts as `quota`, `mentat review` runs on that model, and `mentat ready` counts it as a `fallback` review when no build record of the round names its model ([0056](docs/adr/0056-security-sensitive-pull-requests-get-the-fallback-review-too.md)).

### Changed

- `mentat ready` is not ready while GitHub reports the pull request as conflicting with its base, or behind a base that requires up-to-date branches, or cannot tell whether it can merge.
- With GitHub issues as the backlog, your own instructions may name a backlog home for every item not yet agreed, or separate homes for the Inbox and the Backlog: ideas, found defects, asked-for filings and leftover scope go there, never into a new issue, and agreeing a spec creates the issue with a public-safe summary and the spec. A home named for the Inbox only keeps working as before ([0055](docs/adr/0055-items-not-yet-agreed-stay-in-the-maintainers-backlog-home.md)).

## [2.0.0] - 2026-12-14

### Upgrade notes

One line per breaking change below, with its steps.

- **Breaking:** the checkouts folder, the private word list and the kept-branches switch are read only from `~/.config/mentat/config.json` ([the settings file](docs/settings.md#the-settings-file)). Move each old file into its key, then delete it: `~/.config/mentat/checkouts-folder` to `MENTAT_CHECKOUTS_FOLDER`, each line of `~/.config/mentat/private-words` to one string of `MENTAT_PRIVATE_WORDS` (tabs are fine), and a `~/.config/mentat/warn-kept-branches` file to `"MENTAT_WARN_KEPT_BRANCHES": true`.
- Second opinions: drop `--lead` from any direct call to `mentat second-opinion` or `mentat-git second-opinion`, and update the core plugin and the `mentat-reviewers` module together.
- Inbox triage: `/mentat-linear:triage` is gone; settle Inbox items in chat.
- Grill: `/mentat-lead:grill` is gone; planning's interview covers it.
- Codex and Antigravity: remove any Mentat install there; Mentat installs only as a Claude Code plugin.

### Changed

- With GitHub issues as the backlog, your own instructions may name another home for the Inbox: undecided ideas and leftover scope go there and never become GitHub issues, are held when it cannot be reached, and an accepted one becomes a new issue with a public-safe summary ([0051](docs/adr/0051-the-inbox-home-is-the-maintainers-choice.md)).
- Ready is a recorded check: `mentat ready <N> --head <commit>` (`mentat-git ready` in a sandbox) passes only on an unmoved head with an eligible finished review, CI passed or none, no missing owner review and a Decisions and Risks section, and records it in the Mentat comment before the Status line goes Ready ([0049](docs/adr/0049-ready-is-a-recorded-check-and-planning-takes-one-yes.md)).
- `mentat pr`, `issue` and `api` writes check the text they publish when they run, in every repository, refusing a private word or home path unless GitHub confirms the target private; the `mentat-public-text` module now denies raw `gh` writes, steering them to those commands, and reads the command line only to find commands, checking the `mentat` a write runs and a graphql query file, not the text they publish ([0050](docs/adr/0050-public-text-is-checked-in-mentats-publish-commands.md)).
- New read-only `mentat stats [--limit <n>]` shows, for recent merged pull requests, hours to the first Ready check, reviewed heads and blocking reviews followed by a new head.
- Planning asks only what changes goals, scope, risk, cost, the Done checks or a one-way door; the rest become numbered `Assumed` lines that one yes on the draft settles ([0049](docs/adr/0049-ready-is-a-recorded-check-and-planning-takes-one-yes.md)).
- Specs list their one-way doors (or None), each with the recommended choice and its main alternative, and the final yes shows them first.
- Build records and reviews share one edited `## Mentat review` comment per pull request, and `mentat build-record` takes `--model` and `--effort`. Older separate comments are still read.
- `mentat review --outside` runs one outside reviewer per pull request, taking turns by pull request number, and every eligible one for security-sensitive changes (access, tokens or the sandbox) or with the new `--all`, which `mentat-git review --outside` also takes.
- Backlog items get an imperative title naming the change and a description with the problem, whom it affects, the outcome wanted and testable acceptance criteria.
- Docs: the architecture page is shorter and ends in a guardrails table, the settings page names only Claude Code's settings, and the outside reviewers page is now `plugins/mentat-reviewers/README.md`.

### Removed

- **Breaking:** the second opinion's `--lead` option; Claude always leads. Both commands refuse `--lead` (exit 64), and `MENTAT_REVIEW_MODEL` and `MENTAT_CLAUDE_PATH` now set only the local pull request review.
- **Breaking:** Inbox triage (`/mentat-linear:triage`); the Inbox stage stays ([0048](docs/adr/0048-inbox-triage-leaves-mentat.md)). ([#683](https://github.com/ericfurspan/mentat/pull/683))
- **Breaking:** the grill skill (`mentat-lead:grill`), which planning's interview covers ([0047](docs/adr/0047-the-grill-is-removed.md)), and the glossary with its check. ([#682](https://github.com/ericfurspan/mentat/pull/682))
- **Breaking:** the Codex and Antigravity plugin manifests and the Codex plugin catalog. ([#677](https://github.com/ericfurspan/mentat/pull/677))
- The invariants page (its code-enforced rows are now the architecture page's guardrails table), the rules' paragraph on naming pull requests and items in chat, and the word caps on the setup page and module descriptions.
- The pre-1.0 upgrade sections of the settings and reviewers pages, and `mentat check`'s warnings for the unread `reviewer-settings`, `git-repos` and `publish-repos` files. ([#683](https://github.com/ericfurspan/mentat/pull/683))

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

[Unreleased]: https://github.com/ericfurspan/mentat/compare/v2.0.0...HEAD
[2.0.0]: https://github.com/ericfurspan/mentat/releases/tag/v2.0.0
[1.0.0]: https://github.com/ericfurspan/mentat/releases/tag/v1.0.0
