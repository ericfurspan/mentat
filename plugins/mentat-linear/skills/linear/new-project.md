# New project and moving to Linear

## New project shape

A new project's overview holds only what is unique to it: a one-line summary of what the project is for, an empty long description and any repository as a link under Resources.

## Moving to Linear

1. Create the project as "New project shape" says, with the maintainer as lead and the team's labels (`SKILL.md` "Labels"), and make sure the team has a started status named In Review.
2. Move the open issues, holding back any with an open closing pull request or an open blocker (`mentat issue view <N> --json blockedBy`) not moving with it, such as one held back or in another repository.
3. Before copying each spec, compare the issue's current spec fingerprint, computed as `mentat:backlog` "Agreement" says, with the one it records (`records.md` in `mentat:backlog`'s folder). Copy the spec unchanged into the new item's `Spec` document. Carry the issue's current assumptions, and under `Decisions:` each line of its body's `## Decisions` that records an objection of the maintainer's ("Decision lines" in that file), unchanged. Carry the copied spec's fingerprint (`mentat:backlog` "Agreement") with any `Agreed by default` line only when the two fingerprints match and none of its blocked-by links is dead (`mentat:backlog` "Blocked-by links"). Otherwise carry no fingerprint, so the item goes back to planning. Post the carried records as append-only comments on the new item, always including `Spec document: <id>`: the one exception to issue comments staying on the issue. Re-create each blocked-by link between moved issues as the connector's relation between their new items.
4. Change the AGENTS.md backlog line to name the project, in a pull request.
5. Close only the moved issues once that change merges.
