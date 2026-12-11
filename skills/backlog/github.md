# Tracker: GitHub issues

Each part maps the `SKILL.md` section it names.

- Stages, one per issue. With stage labels (`idea`, `ready`, `in progress`, `waiting`): Inbox is labeled `idea`, Todo `ready`, In Progress `in progress`, Backlog any other open issue, Done a closed issue; `waiting` marks a wait on the maintainer beside the stage label. Without them: Inbox is an open issue whose opening sentence says it waits in the Inbox, In Progress one with a branch or pull request, Todo one listed in the pinned issue's order, Backlog any other open issue, Done a closed one.
- Stage writes. Accept removes `idea` (or the Inbox sentence) and writes the item shape's opening sentence. Agreement, a new issue included, adds `ready` where labels are used, appends the issue to the pinned order where there is one, and clears any Inbox mark (`idea` or the Inbox sentence). Creating its branch replaces `ready` with `in progress`. At its last pull request's merge, `Closes #` closes the issue; drop it from the pinned order.
- Item shape: the opening sentence, wait block and any open decision section, then a `## Current plan` section in place of the `Now:` and links lines (replaced in place; a longer plan goes in a comment), a `## Decisions` section of decisions lines (`records.md` "Decision lines"), then the spec.
- Waits on the maintainer: a step value GitHub records may not hold, such as a local path, is stated in general terms there, and the message carries the real command.
- Where the spec lives: the body's `## Spec` section, last, running from its heading to the end of the body; nothing is written below it. Its body, without the heading line, is the spec. An older issue's `## Agreed request` heading is read the same way.
- The order of agreed work: the pinned issue, where the repository uses one, next first, without closed or parked issues. With stage labels, a `ready` issue missing from it ranks after the listed ones, oldest first.
- Reading an item: the maintainer is the repository's owner when the owner is a user account; when it is an organization or cannot be read, no comment counts as theirs. The answer reply is one new comment linking each answered comment's `#issuecomment-` anchor.
- Triage outcomes. Accept: the issue becomes the item. Close: `mentat issue close <N> --reason "not planned"`, with the reason in a comment. Merge: `mentat issue close <N> --reason duplicate`, with a comment naming the target. Later: a dated comment.
- Blocked-by links: write with `mentat issue edit <N> --add-blocked-by <M>`, read with `mentat issue view <N> --json blockedBy`, then each blocker with `mentat issue view <url> --json state,stateReason`: done only when closed as completed; closed as not planned or duplicate, the link is dead.
- When an issue closes with merged scope still not agreed, file that scope as one Inbox issue naming it.
- Each issue gets one type label from the repository's own (GitHub defaults: `bug`, `enhancement`, `documentation`, `question`).
