# Security-sensitive pull requests get the fallback review too

Status: Accepted.

Supersedes [0053](0053-a-claude-review-counts-only-as-a-labeled-fallback-when-outside-reviewers-run-out-of-usage.md) in part, for its rule that a security-sensitive change waits: a pull request touching an access, token or sandbox path, or reviewed with `--all`, stayed `Not reviewed` until the outside reviewer's quota reset, which could take days and blocked fixes, including fixes to the reviewer code itself, which is on that path list. The maintainer decided that a head is quota-blocked whenever every outside reviewer its outside review chose stopped at its usage quota and none finished, whatever chose them, so these pull requests get the same labeled `fallback` review as any other. The cost is that a security-sensitive change can reach Ready with only that weaker, labeled review when every chosen outside reviewer is out of usage.
