# One plan check per item, held by a hook

Status: Accepted.

Planning ran a proposal check before every decision question and the agreement question, and redid the plan check after any change at agreement, so one item could take many checker runs while instruction text alone set the limit. Now the plan check runs once per item, after the maintainer's decisions, on the plan and the drafted agreement question, and a change after it gets no second plan check but is listed at agreement as a change no check saw; the maintainer agreed to that looser agreement rule. In Claude Code, the `plan-check-limit` hook enforces the limit per session and key, allowing one retry only after a reply with no verdict line, and fails open with a warning when it cannot read or write its state, since it is a net for mistakes and blocking every plan check on a broken state folder would cost more than an extra check.
