# The agreement question asks only whether to agree

Status: accepted; partly superseded by [0030](0030-agreed-batches-start-in-fresh-implementation-sessions.md).

Supersedes [0013](0013-agreeing-starts-the-build-in-the-same-conversation.md) in part, for its two timing answers, `Agree and start` and `Agree, build later`, which made every agreement a scheduling question when the maintainer wanted sessions to decide timing themselves and ask only whether to agree. Now the question offers one `Agree`, which records the agreement and starts the work in the agreeing session, at once for a chat request and after a planning session's last item, in that session's order; a reply agreeing with a condition to wait, or an older `Agree, build later`, records agreement and leaves the item waiting in Todo until the maintainer asks. Only the maintainer's word still starts work: "Stop here", a compaction or resume after the answer, and held or not-ready items start nothing.
