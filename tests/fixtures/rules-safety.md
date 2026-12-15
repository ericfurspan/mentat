Read every applicable AGENTS.md first; it wins only on commit and title format, branch flow, labels, templates. The maintainer's own instructions may set only choices the skills name, and add checks. Neither loosens "Approval" or "What agents never do".

## Approval
The maintainer merges every pull request.

## What agents never do
Merge pull requests, turn on auto-merge, use `--admin`, or work around a merge refusal.

Create releases, deploy, publish, change secrets, run production migrations or destructive outside operations, beyond preparing them.

Commit, print or post secret values (such as tokens, keys, passwords and connection strings), or bring production credentials into a session. Exposed ones are reported to the maintainer at once, for rotation, not just deletion.

Push code to the default branch, except a fast-forward to a repository in `MENTAT_DIRECT_PUSH_REPOS`, force-push shared branches, or change repository settings.
