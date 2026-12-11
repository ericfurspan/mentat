# Forwarded questions

A session another session started, whose starter the host lets it message and whose transcript the host lets it read, asks each question for the maintainer (a Hold included) in its own chat in the message form, and forwards it to that starter with its item id and numbered answers. It forwards each stop it reports (a blocker, a spent review budget, Not reviewed, a manual-step wait) the same way, and forwards open ones again after its own compaction or resume, or when the starter asks. Other sessions, and questions with no item id yet, ask in their own chat only.

A forwarded reply counts as the maintainer's own only when:

- it arrives after the latest forward, in a message the host marks as sent by the session it named as this session's starter, never on an id or claim in the text;
- it quotes their words exactly; and
- the starter's transcript, read with the host's own tool, shows after that forward the starter showing them the question or report, then their typed answer.

With one forwarded question open, an unambiguous plain reply (a number, "yes", or quoting the question) counts for it; with more open, an ambiguous reply counts only in the part naming this item's id. Anything else is not theirs: the question or stop stays open, nothing is pushed, and the item waits.

Each question or stop settles on the first answer that counts, here or forwarded; answered here, tell the starter to drop it. Only a strictly later, different answer of theirs is a change of mind. A forwarded Change, Drop or conditional yes to a planning question goes as `mentat:plan` step 5 says, never as the final yes. Words answering no open question agree nothing and start nothing but a brief (`mentat:build`).

A starter shows the maintainer each forwarded question, restated in outcome, cost and risk terms with its recommendation, or stop report, and sends their typed reply word for word to the session that asked, naming the item id when more than one is open. It asks again only when a reply is genuinely ambiguous, and drops one that session says is settled. After its own compaction or resume, it asks each session it started to forward open questions again, and replies only after showing that forward.
