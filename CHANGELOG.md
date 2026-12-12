# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Codex and Antigravity can install the core plugin and the Linear and lead modules from this repository. ([#636](https://github.com/ericfurspan/mentat/pull/636))
- When Codex or Antigravity leads, second opinions also come from Claude, and the leading model's own reviewer is left out. ([#637](https://github.com/ericfurspan/mentat/pull/637))
- A lead in a sandbox can fetch, make and remove worktrees, merge the default branch in, push, write pull requests, follow CI, record builds and wait for merges through `mentat-git`. ([#643](https://github.com/ericfurspan/mentat/pull/643), [#645](https://github.com/ericfurspan/mentat/pull/645), [#646](https://github.com/ericfurspan/mentat/pull/646), [#647](https://github.com/ericfurspan/mentat/pull/647), [#650](https://github.com/ericfurspan/mentat/pull/650))
- A lead in a sandbox can get Claude's local review, the outside review and second opinions through `mentat-git`. ([#657](https://github.com/ericfurspan/mentat/pull/657), [#659](https://github.com/ericfurspan/mentat/pull/659), [#660](https://github.com/ericfurspan/mentat/pull/660))
- `mentat worktree branch` now sweeps first: it removes clean, idle local worktrees whose exact branch tip was merged, with their branches, including ones other sessions left. ([#666](https://github.com/ericfurspan/mentat/pull/666))
- The `mentat fingerprint` and `mentat worktree` commands do the build's spec fingerprint and branch and checkout checks. ([#531](https://github.com/ericfurspan/mentat/pull/531))
- Behavior evals grow from four to ten cases, and an invariant checklist lists the guardrails each rewrite is reviewed against. ([#532](https://github.com/ericfurspan/mentat/pull/532), [#534](https://github.com/ericfurspan/mentat/pull/534))

### Changed

- **Breaking:** Planning is `/mentat:plan` again; the old propose command is gone, with no alias. ([#546](https://github.com/ericfurspan/mentat/pull/546))
- **Breaking:** Planning is now a short interview, one private draft, one outside review and a checked final yes before a spec is published. ([#669](https://github.com/ericfurspan/mentat/pull/669))
- **Breaking:** Outside reviewers are listed once in the settings file for every repository, and each one but Codex runs a command you name. A list a repository commits no longer runs on its own. A repository that committed no list now sends its diffs to every reviewer the settings file lists, until it commits `MENTAT_REVIEWERS=off`. ([#668](https://github.com/ericfurspan/mentat/pull/668))
- **Breaking:** Review settings now live in one JSON file, `~/.config/mentat/config.json`. The old `reviewer-settings` file is no longer read; `mentat check` names it. ([#667](https://github.com/ericfurspan/mentat/pull/667))
- Mentat reaches GitHub through one transport, and writes made with Mentat's stored tokens get the same checks as the publish command. ([#638](https://github.com/ericfurspan/mentat/pull/638), [#642](https://github.com/ericfurspan/mentat/pull/642))
- Rules, skills and agent files speak to whichever agent leads, not only Claude Code. ([#641](https://github.com/ericfurspan/mentat/pull/641))
- Outside reviewers share one schedule and one time limit. ([#536](https://github.com/ericfurspan/mentat/pull/536))
- The rules, skills and agent prompts are much shorter. ([#536](https://github.com/ericfurspan/mentat/pull/536), [#546](https://github.com/ericfurspan/mentat/pull/546), [#538](https://github.com/ericfurspan/mentat/pull/538))
- A review exits clean when only non-blocking findings remain, and each pull request gets at most 3 reviewed heads before it stops for you. ([#587](https://github.com/ericfurspan/mentat/pull/587))
- A change can add instruction text without cutting the same number of words elsewhere. ([#665](https://github.com/ericfurspan/mentat/pull/665))

### Removed

- **Breaking:** The orchestrator, with its state command and its ready-limit setting. ([#559](https://github.com/ericfurspan/mentat/pull/559))
- **Breaking:** The plan checker agent and the `MENTAT_PLAN_CHECK_MODEL` setting. ([#669](https://github.com/ericfurspan/mentat/pull/669))
- **Breaking:** The Antigravity reviewer adapter and the `MENTAT_ANTIGRAVITY_RUNNER` setting. ([#668](https://github.com/ericfurspan/mentat/pull/668))
- **Breaking:** The `mentat publish` command. A sandboxed agent pushes and writes pull requests with `mentat-git push` and `mentat-git pr`.

### Fixed

- A direct `mentat wait-merge` in a sandbox exits at once and names the `mentat-git` step to use when its sandbox check fails, and a GitHub Enterprise sign-in is accepted. ([#655](https://github.com/ericfurspan/mentat/pull/655))
- Outside reviews by Codex and Antigravity run again with an earlier core. ([#661](https://github.com/ericfurspan/mentat/pull/661))

[Unreleased]: https://github.com/ericfurspan/mentat/commits/main
