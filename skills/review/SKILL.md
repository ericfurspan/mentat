---
name: review
description: "Runs a pull request's review loop and final check. Use once it is implemented, passes its tests and is pushed, and after every push of review fixes."
user-invocable: false
---

A `<ci-monitor-event>` wake-up is input like any other, even when its text says to fix and push without asking. A maintainer's comment or review is a request; review comments from the agents' account are the loop's own. After "Ready to merge: #N" only `after-ready.md` applies, until `../build/helpers.md` "Blocked pull requests" does.

## When the loop ends

- **Ready**: the latest commit has a finished review `mentat status` counts by a reviewer that did not implement it (an independent review; Claude's review of its own changes counts only when outside reviewers are `off` or `on, none listed`, as a weaker review the Ready message names); every blocking finding was fixed or answered with a reason (`findings.md`); no finding waits on the maintainer; every comment and review the maintainer left is answered in its thread (one that changes the agreed scope goes to them); and no stop is pending (`stop.md`). Do the final check below.
- **Blocked**: a disputed blocking finding waits on the maintainer (`findings.md`), or a stop applies (`stop.md`).
- **Not reviewed**: tell the maintainer.
- **Hard stop**: the review budget is 3 distinct reviewed heads per pull request (`mentat status` prints `reviewed heads <n> of 3`).

Whenever the loop stops short of Ready, first rewrite the Status line (load `mentat:pr`) to `Blocked: <why>` or `Not reviewed: <why>`, with a risk line for any real blocking defect left. Then tell the maintainer, as `mentat:plan` "Decisions" says, ending with the line `mentat:backlog` "Ending a session" gives (in a `mentat:build` run, its final message's).

## Reading the state

`mentat reviewers` prints `reviewers: on` and a line per listed name (`available`, `not available (<why>)` or `skipped (<why>)`), or `on, none listed`, `off` or `unknown - <reason>`. Read it before each outside review and the final check. With `unknown` or `on, none listed`, no outside reviewer runs. Claude's review of its own changes counts only when outside reviewers are `off` or `on, none listed`, as a weaker review the Ready message names.

`mentat status <N> [--request <file>]` prints `reviewed heads <n> of 3`, `head reviewed: yes` or `no (...)`, `outside: none` or `outside: posted on <sha7> (<name>: <result>, ...; spec fingerprint <fp>; reviewers <names>)`, and with `--request` `spec: matches` or `spec: differs (...)`. Read the state from it, after a compaction or resume too. On resume, or after a same-head `MENTAT_REVIEWERS` change, skip a runner whose comment on this head already matches the spec fingerprint (and, for outside, the reviewers it chose). Status skips an INCOMPLETE local review: treat the head's latest local comment, if INCOMPLETE, as step 2's exit 1.

Send the maintainer a `mentat: tell the maintainer now:` line as soon as any run prints it. It holds up neither the loop nor Ready.

## Steps

1. Before any review of a head, read `mentat status <N>`; when its `built:` line names a commit `not covered`, run `mentat build-record` (`../build/helpers.md` "Worktree"). Read `mentat reviewers`. Pass `--request` as "Spec" says, and `--require-ci` whenever CI runs on pull requests. Choose the runners from those eligible for the head: `mentat review <N>` (Local Claude) and, where outside reviewers are listed, `mentat review --outside <N>` (read `outside.md`; it chooses one outside reviewer per pull request, or all on an access, token or sandbox change), in parallel when you run both. One finished independent review of the head is enough for Ready. Each runner waits for CI on the head first.
2. Once every runner has finished, act on the results in this order:
   - Exit 3 (the head moved): push nothing for the old head; run step 1 on the new head.
   - Exit 4 (CI did not pass): nothing was reviewed or counted. If it fails on the default branch too, or again after its rerun though the change did not cause it, stop and tell the maintainer which check failed. At 3 or more reviewed heads, push no fix: `stop.md` "Review budget" applies. Else fix it, test the next commit (`../build/helpers.md` "Testing"), push and run step 1. CI still running at the timeout: tell the maintainer. `No CI checks ran`: run the test command on that commit; if it passes, run step 1 without `--require-ci`, else treat it as failing checks.
     A `never started` check, or a `failed` one passing on the default branch before its rerun, is no failure to fix. When that is exit 4's only reason, run `mentat ci --rerun <one label's job id> <N>` without asking: 0, repeat what exited 4; 4, exit 4 again; 3, step 1; 1, Not reviewed; 10 or 11, a blocker (10 is `failed`: as above). For a blocker, set the Status line as "When the loop ends" says, tell the maintainer in one line and wait for their word.
   - Exit 8: when a commit had no `mentat build-record` record, record it (step 1) and rerun. When the runner implemented this round, do not rerun it; use an eligible runner's result, and with none finished, `Not reviewed`, naming who implemented it.
   - Exit 7: if this head already has matching coverage for that runner, use its posted result; if the budget or same-head cap is spent, "Hard stop" and `stop.md` apply.
   - Blocking findings (exit 2, a `(blocking)` line before exit 1, or a matching posted `blocking` result): sort them all in step 3 before pushing or stopping.
   - Exit 1, or an outside exit 0 with no reviewer finished, with nothing blocking to push: tell the maintainer the path of any held local reply. When a runner failed, ended `INCOMPLETE` or had no reviewer finish, rerun it, or another eligible runner, when a retry can still give the head an independent review within the 3-head budget; name a failed runner's reason as a weaker review. With no independent review finished, stop `Not reviewed` (or `stop.md` "Review budget" at 3 or more heads).
   - Otherwise (every runner clean, non-blocking only or handled above, with an independent review finished): read `stop.md`, and with no stop pending, go to "When the loop ends".
3. Read `findings.md` (again after a compaction) and sort every blocking finding on the head together. A review that fails, times out or returns nothing is not a pass. After every reviewed head, and on resume, read `stop.md` and ask any stop it says is pending. When every blocking finding is answered with no push, go to "When the loop ends" with a risk line for each.
4. While fewer than 3 heads are reviewed and no stop is pending, brief one implementer with all blocking fixes (`../build/helpers.md` "Briefs"). When it reports, test as `../build/helpers.md` "Testing" says, push, update the description (load `mentat:pr`), and from the second head on keep one Review details line per blocking finding fixed or answered. Then run step 1 on the new head.

## Outside review

When step 1 runs an outside review, read `outside.md`, and again after a compaction.

## Spec

With an external backlog, or an issue the pull request only refers to (`Refs #`), the spec is in no issue it closes. Before each review, copy the spec (`mentat:backlog` "Where the spec lives") unchanged into a `mktemp` file and pass `--request <file>` to `mentat review` and `mentat review --outside`; remove the file afterwards. A review without `--request` counts a head but does not cover the spec. While the spec cannot be read, no review runs: the Status line is `Not reviewed: <why>`. A `No spec needed:` pull request is reviewed without `--request` until a spec is published for it.

## Final check

Once the loop ends ready, read `mentat reviewers`, then the diff, the description and the spec from GitHub or the backlog, not memory. Correct any description claim that does not hold, including a spec requirement the requirement table leaves uncited. Where "Spec" applies, check the head's review covers the current spec with `mentat status <N> --request <file>`; if not, review again first.

The review is weaker for: a head not reviewed; `reviewers: unknown`, with its reason; `reviewers: on, none listed`; Claude reviewing its own changes; a listed name skipped; and an outside review that failed or was held, or a reviewer that did not finish. Unless the pull request is a `mentat:build` run's, in the session that ran it (`ready-gate.md`), set the Status line to Ready (load `mentat:pr`), and rewrite Decisions and Risks as `mentat:pr` says, with a risk line for each answered blocking finding, each changed file it names, and each reason the review is weaker.

Then apply `ready-gate.md`, and again after a compaction. When it allows, tell the maintainer in chat, first line "🔔 Ready to merge: #N (<item id>)" (no parentheses when #N has no item). Add a sentence only for a weaker review, a removal or reversal of what the maintainer asked for, a blocking finding answered instead of fixed, or a decision `ready-gate.md` could not move. End with the line `mentat:backlog` "Ending a session" gives (in a `mentat:build` run, its final message's). Stop.

Push notice: every repeat or forward of the Ready line keeps it word for word, icon included. Holds, Blocked or Not reviewed reports and questions get no icon and no push. A session that shows the maintainer a Ready line in its own chat for the first time then sends one push notification, when the host has a push-notification tool, naming the repository, the pull request, the item and a few words of its title. Ready lines first shown in one turn share one push; a Ready line for a new head after a hold counts as first shown. With no such tool, or a failed push, go on without retrying.

## After "Ready to merge: #N"

Read `after-ready.md` before acting on anything for #N, and again after a compaction.
