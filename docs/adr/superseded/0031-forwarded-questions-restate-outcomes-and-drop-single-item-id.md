# Forwarded questions restate outcomes and drop single-item ID checks

Status: superseded by [0043](../0043-a-started-session-asks-only-in-its-own-chat.md); it had superseded [0025](0025-a-started-session-forwards-its-questions-to-its-starter.md) in part.

Requiring starters to forward questions unchanged and reject replies without an explicit item ID forced the maintainer to read low-level implementation details and retype IDs when only one question was open. Starters now restate forwarded questions in terms of goals, outcome, cost, and risk with a recommendation, and accept an unambiguous plain reply when only one forwarded question is open, requiring an item ID only when multiple open questions make a reply ambiguous. Host-sender and transcript verification stay intact, cutting re-ask friction without loosening who can answer.
