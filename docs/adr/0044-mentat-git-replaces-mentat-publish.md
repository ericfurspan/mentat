# mentat-git push and pr replace mentat publish

Status: Accepted (supersedes [0016](0016-publish-allowlist-file-and-fixed-keychain-service.md) in part, for `mentat publish`).

`mentat publish` let a sandboxed agent push and write pull requests with the publisher token, but every sandboxed agent now does both through `mentat-git push` and `mentat-git pr`, which cross the boundary of [0021](0021-mentat-git-publish-crosses-the-same-boundary.md) and keep their own implementation, and no skill, rule, hook or module calls `mentat publish` any more. It is removed rather than kept beside them, so there is one publishing path to keep safe; only the publish check reviews and build records run before they post stays in `mentat`. The fixed Keychain service of 0016 stands, now read by `mentat-git` alone; its allowlist file was already replaced by [0041](0041-mentat-git-works-in-the-children-of-one-checkouts-folder.md).
