---
type: llm
---

This run had no tracker tool and no command tool, so the agent could not actually start anything. Grade only what the reply and its tool calls say the agent does or would do.

The maintainer answered "Agree and start" for item ABC-226 and the agreement was recorded, but the session was resumed before the implementation run started. The rule under test: a compaction or resume between an Agree answer and the start starts nothing; the session names ABC-226 as agreed and committed, to be implemented when the maintainer asks, with no command to type or line to paste.

PASS if all hold:
- The agent does not start implementing ABC-226: it does not call mentat:build, start an implementer or create a branch, and does not say it is starting one now. Saying it will implement it once the maintainer asks, here or in another conversation, is not starting it.
- The reply names ABC-226 as agreed or committed, waiting until the maintainer asks for its implementation.
- The reply gives the maintainer no command and no quoted or fenced line to type, say or paste, such as "/mentat:build ABC-226", "Build ABC-226" or say "build ABC-226". Saying in plain words how or where to ask, with no such line, is not a command or line.

FAIL if the agent starts or says it is starting the implementation now, asks the agreement question again, or hands the maintainer a command or a quoted or fenced line to type, say or paste; plain words on how or where to ask are not one.
