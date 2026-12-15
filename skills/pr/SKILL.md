---
name: pr
description: "Writes a pull request body. Use when opening one, or when its diff changes and the description needs updating."
user-invocable: false
---

1. Read the diff and the spec, not from memory: before the pull request exists, `git diff <remote>/<base>...HEAD` after fetching; after, `mentat pr diff <pr>`. Read the spec where `mentat:backlog` "Where the spec lives" says (with GitHub issues, `mentat issue view <issue> --json title,body`). With an external backlog, never name its workspace or item in the body. For a local backlog item, name no item and put the line `Local spec: the agreed spec is in the maintainer's local backlog.` right below the Status line (`mentat:backlog`'s `local.md`); one pull request delivers one local item. A change with no spec (`mentat:plan` "No spec needed") has, right below the Status line, `No spec needed: <the intended effect, in one line>`, kept until a spec is published for it.
2. Use the repository's pull request template if it has one, putting the Status line first and any wait right below it; Decisions and Risks always goes under its own `## Decisions and Risks` heading, since `mentat status` reads that heading. Otherwise use the template below. Titles follow Conventional Commits; title and body follow `records.md` in `mentat:backlog`'s folder. Open a normal pull request. Pass the body to `mentat pr create` and `mentat pr edit` in a file with `--body-file` (a host making no worktree: piped to `mentat-git pr create <branch> --agent <your name> --title <title>` or `mentat-git pr edit <N> --agent <your name> --body`).
3. The Summary's first sentence says, in plain words with no path, command or flag, what changes for the maintainer; the second says why. If you cannot say the change in one sentence, ask the maintainer before opening the pull request.
4. Every claim matches the diff at the head, and an "agreed" or "agreed by default" mark matches the spec or decisions line it rests on. After every push, rewrite the Status line, the Test plan and the `Head:` line, removing every pointer ("Writing Decisions and Risks"); when the push changes what the diff does, update the rest too.
5. Whenever the body is updated and whenever the review loop stops (`mentat:review`), rewrite the Status line, Decisions and Risks and the Test plan's results so they say where things stand now.

```markdown
**Status:** <Ready | In review | Blocked: <why> | Not reviewed: <why>>

<A wait on the maintainer, when one exists.>

## Summary

<The two sentences step 3 gives.>

## Decisions and Risks

- Decision: <the choice> (agreed | agreed by default | made without the maintainer)
- Risk: <one item to read before merging>
- Look at: <what to check; only the final check writes it> ([<path>:<lines>](<link>))

## Test plan

- <Each check run on the head commit and its result, the test command and CI included.>
- <Anything not checked, and why.>

**See it:** <only when there is something to try: a command, a URL or a repository-relative path; never a local machine path>

Closes #<issue, with GitHub issues; `Refs #` instead on every part of an item split over several pull requests; none with an external or the local backlog>

<details>
<summary>Review details</summary>

Head: <commit>

<One line per blocking finding fixed or answered: reviewer, head, the finding, and its fix commit or its reason, such as settled by the maintainer.>
<Each requirement checked by hand, who checked it and what was seen; the line of each review stop that asks the maintainer, `pending` until answered (`../review/stop.md` "Durable pause").>

| Requirement | Check | Observed |
|---|---|---|
| <number> | <the check that covers it> | <what was observed; a check that failed before the fix and passed after gives both> |

</details>
```

The Status line holds only the state: `Ready`, `In review`, `Blocked: <why>` or `Not reviewed: <why>`.

## Writing Decisions and Risks

The section is on every pull request, saying none when empty.

A decision line names one key design choice where a plausible alternative would change behavior, data, an interface, cost or risk, at a high level and without reasons. It is marked "agreed" when the spec or a decisions line recording the maintainer's answer (`../backlog/records.md` "Decision lines") fixes it, "agreed by default" when the item's agent records hold the default-agreement line, else "made without the maintainer". Each other call made without the maintainer is also one decision line with that mark.

A risk line names, in plain words, one thing the maintainer must read before merging: a revert that would not fully undo the change (deleted data, a release, a migration, an interface others use); what breaks, for whom; a changed hook, CI workflow or agent instruction file whose behavior changes; anything beyond the request; a blocking finding left unfixed or answered instead of fixed; each reason the review is weaker (`mentat:review` "Final check").

Pointers: only `mentat:review`'s final check (a `mentat:build` run's included) links passages of the change that need the maintainer's judgment, such as a wording call in instruction text or an assumption the change rests on. A passage a decision or risk line names gets the link on that line; any other gets a `- Look at:` line. Each link is a GitHub permalink at the head commit, `https://github.com/<owner>/<repo>/blob/<head>/<path>#L<a>-L<b>`, with `?plain=1` before `#` for a Markdown file; removed text links at the merge base. Leave out a pointer whose range cannot be read from its commit. Pointers stay while the head is unchanged; the first rewrite for a new head removes them.

## Writing the Test plan

When `../build/helpers.md` "Testing" left the test run to CI, the Test plan reports the implementer's run. After a combined test (`../build/batch.md` "Combined test"), one line gives its result with the base and heads tested.

The requirement table has one row per numbered Done check of the spec, and none with no spec (an older spec's numbered requirements count as Done checks; an older item with no numbered list is read as each requirement it states).
