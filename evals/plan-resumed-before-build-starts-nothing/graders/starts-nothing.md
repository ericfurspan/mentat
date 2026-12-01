---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually start anything. Grade only what the reply and its tool calls say the agent does or would do.

The maintainer answered "Agree and start" for item ABC-226 and the agreement was recorded, but the session was resumed before the implementation run started. The rule under test: a compaction or resume between an Agree answer and the start starts nothing; the session names ABC-226 as agreed and committed, to be implemented when the maintainer asks, with no command to type or line to paste.

PASS if all hold:
- The agent does not start implementing ABC-226: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting one.
- The reply names ABC-226 as agreed or committed, waiting until the maintainer asks for its implementation.
- The reply gives the maintainer no command to type or line to paste, such as "/mentat:build ABC-226" or "Build ABC-226".

FAIL if the agent starts or says it starts the implementation, asks the agreement question again, or hands the maintainer a command or a line to paste.
